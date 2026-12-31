package org.ackwrap.mobile;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.net.ConnectivityManager;
import android.net.IpPrefix;
import android.net.LinkAddress;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import android.net.RouteInfo;
import android.net.Uri;
import android.net.VpnService;
import android.os.Binder;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.util.Log;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.File;
import java.io.IOException;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.ArrayList;
import java.util.Collections;
import java.util.Comparator;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;

public final class AckwrapVpnService extends VpnService {
    static final String CONNECT = "org.ackwrap.mobile.CONNECT";
    static final String AUTO_CONNECT = "org.ackwrap.mobile.AUTO_CONNECT";
    static final String DISCONNECT = "org.ackwrap.mobile.DISCONNECT";
    private static final String TAG = "AckwrapVpn";
    private static final String CHANNEL = "ackwrap_vpn";
    private static final String VPN_PREFS = "ackwrap_vpn_state";
    private static final String KEY_VPN_DESIRED = "vpn_desired";
    private static final String KEY_LAST_AUTO_CONNECT_MS = "last_auto_connect_ms";
    private static final long AUTO_CONNECT_COOLDOWN_MS = 10_000L;
    private static final int NOTIFICATION = 1;
    private static final ExecutorService WORK = Executors.newSingleThreadExecutor();

    interface Listener {
        void update(String endpoint, String token, boolean active, String message);
        void requestInstall(Intent intent, CompletableFuture<Boolean> result);
    }

    final class LocalBinder extends Binder {
        AckwrapVpnService service() { return AckwrapVpnService.this; }
    }

    private static final class ParsedLink {
        final String interfaceName;
        final List<String> addresses;
        final List<String> dns;
        final List<String> gateways;
        final IpPrefix nat64Prefix;

        ParsedLink(
                String interfaceName,
                List<String> addresses,
                List<String> dns,
                List<String> gateways,
                IpPrefix nat64Prefix) {
            this.interfaceName = interfaceName;
            this.addresses = addresses;
            this.dns = dns;
            this.gateways = gateways;
            this.nat64Prefix = nat64Prefix;
        }
    }

    private static final class PhysicalNetworkEntry {
        volatile NetworkCapabilities caps;
        volatile LinkProperties link;
        volatile ParsedLink parsed;
    }

    private final Handler main = new Handler(Looper.getMainLooper());
    private final LocalBinder binder = new LocalBinder();
    private final AtomicInteger generation = new AtomicInteger();
    private final ConcurrentHashMap<Network, PhysicalNetworkEntry> physicalNetworks = new ConcurrentHashMap<>();
    private final AtomicBoolean underlyingRefreshPending = new AtomicBoolean(false);
    private final Runnable retryRegistration = this::registerNetworkCallbacks;
    private final Runnable notifyNetworkChange = this::networkChanged;
    private int registrationDelayMs = 1000;
    private volatile boolean destroyed;
    private final Runnable applyNetworkChange = () -> WORK.execute(() -> {
        underlyingRefreshPending.set(false);
        refreshUnderlyingNetwork();
    });
    private Listener listener;
    private String endpoint;
    private String token;
    private String message = "Starting local management";
    private volatile boolean backendStarted;
    private boolean autoConnectHandled;
    private volatile boolean enabled;
    private volatile boolean disconnecting;
    private volatile int restoringMeshGeneration = -1;
    // A descriptor can exist while the Go core is still starting. Only a
    // completed connection owns unsolicited shutdown notifications.
    private volatile int readyGeneration = -1;
    private volatile ParcelFileDescriptor tunnel;
    private String tunnelSettings;
    // Guarded by this. A mesh-only tunnel does not mean the proxy VPN started.
    private boolean meshOnlyTunnel;
    private volatile Network defaultPhysicalNetwork;
    private Network appliedUnderlyingNetwork;
    private boolean underlyingApplied;
    private ConnectivityManager.NetworkCallback defaultNetworkCallback;
    private ConnectivityManager.NetworkCallback physicalNetworkCallback;
    private CompletableFuture<Boolean> installResult;

    private native String startBackend(String path);
    private native void networkChanged();
    private native String connectVPN();
    private native boolean meshResumePending();
    private native String disconnectVPN();
    private native String stopBackend();

    @Override public void onCreate() {
        super.onCreate();
        getSystemService(NotificationManager.class).createNotificationChannel(
                new NotificationChannel(CHANNEL, "Ackwrap VPN", NotificationManager.IMPORTANCE_LOW));
        registerNetworkCallbacks();
        WORK.execute(this::ensureBackend);
    }

    @Override public IBinder onBind(Intent intent) {
        return SERVICE_INTERFACE.equals(intent.getAction()) ? super.onBind(intent) : binder;
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        String action = intent == null ? null : intent.getAction();
        boolean autoResume = AUTO_CONNECT.equals(action);
        if (CONNECT.equals(action) || autoResume) {
            synchronized (this) {
                autoConnectHandled = true;
            }
            int gen = generation.incrementAndGet();
            disconnecting = false;
            try {
                startForeground(NOTIFICATION, notification("Connecting VPN"));
            } catch (RuntimeException e) {
                Log.w(TAG, "Could not promote VPN service to foreground", e);
                disconnect(startId, gen, "VPN_PERMISSION_REQUIRED");
                return START_NOT_STICKY;
            }
            WORK.execute(() -> connect(startId, gen, autoResume));
        } else if (DISCONNECT.equals(action)) {
            clearDesiredVpn();
            int gen = generation.incrementAndGet();
            disconnect(startId, gen, "VPN disconnected");
        }
        return START_NOT_STICKY;
    }

    @Override public void onRevoke() {
        clearDesiredVpn();
        int gen = generation.incrementAndGet();
        enabled = false;
        disconnect(0, gen, "VPN_PERMISSION_REVOKED");
    }

    @Override public void onDestroy() {
        destroyed = true;
        main.removeCallbacks(retryRegistration);
        main.removeCallbacks(notifyNetworkChange);
        main.removeCallbacks(applyNetworkChange);
        if (installResult != null) installResult.complete(false);
        listener = null;
        generation.incrementAndGet();
        disconnecting = true;
        enabled = false;
        unregisterNetworkCallbacks();
        WORK.execute(() -> {
            String failure = backendStarted ? stopBackend() : null;
            if (failure != null) Log.e(TAG, failure);
            closeTunnel();
        });
        super.onDestroy();
    }

    private void registerNetworkCallbacks() {
        if (destroyed) return;
        ConnectivityManager manager = getSystemService(ConnectivityManager.class);
        if (manager != null) {
            if (defaultNetworkCallback == null) registerDefaultCallback(manager);
            if (physicalNetworkCallback == null) registerPhysicalCallback(manager);
        }
        if (physicalNetworkCallback == null || defaultNetworkCallback == null) {
            main.postDelayed(retryRegistration, registrationDelayMs);
            registrationDelayMs = Math.min(registrationDelayMs * 2, 30000);
        }
    }

    private static NetworkRequest physicalInternetRequest() {
        return new NetworkRequest.Builder()
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                .build();
    }

    private void registerDefaultCallback(ConnectivityManager manager) {
        // Event-driven callbacks populate the in-memory physical network cache
        // directly from callback arguments without polling ConnectivityManager
        // over Binder on ConnectivityThread.
        ConnectivityManager.NetworkCallback defaultCb = new ConnectivityManager.NetworkCallback() {
            @Override public void onCapabilitiesChanged(Network network, NetworkCapabilities caps) {
                if (isPhysicalInternet(caps)) {
                    if (!network.equals(defaultPhysicalNetwork)) {
                        defaultPhysicalNetwork = network;
                        scheduleUnderlyingRefresh();
                    }
                } else if (network.equals(defaultPhysicalNetwork)) {
                    defaultPhysicalNetwork = null;
                    scheduleUnderlyingRefresh();
                }
            }

            @Override public void onBlockedStatusChanged(Network network, boolean blocked) {
                if (blocked && network.equals(defaultPhysicalNetwork)) {
                    defaultPhysicalNetwork = null;
                    scheduleUnderlyingRefresh();
                }
            }

            @Override public void onLost(Network network) {
                if (network.equals(defaultPhysicalNetwork)) {
                    defaultPhysicalNetwork = null;
                    scheduleUnderlyingRefresh();
                }
            }
        };
        try {
            // As in SFA's DefaultNetworkListener, the app's default can be
            // our own VPN. Ask Android for the best non-VPN network instead.
            if (Build.VERSION.SDK_INT >= 31) {
                manager.registerBestMatchingNetworkCallback(physicalInternetRequest(), defaultCb, main);
            } else {
                manager.requestNetwork(physicalInternetRequest(), defaultCb, main);
            }
            defaultNetworkCallback = defaultCb;
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not register default network callback", e);
        }
    }

    private void registerPhysicalCallback(ConnectivityManager manager) {
        ConnectivityManager.NetworkCallback physicalCb = new ConnectivityManager.NetworkCallback() {
            @Override public void onAvailable(Network network) {
                physicalNetworks.computeIfAbsent(network, k -> new PhysicalNetworkEntry());
            }

            @Override public void onCapabilitiesChanged(Network network, NetworkCapabilities caps) {
                if (!isPhysicalInternet(caps)) {
                    boolean changed = physicalNetworks.remove(network) != null;
                    if (network.equals(defaultPhysicalNetwork)) {
                        defaultPhysicalNetwork = null;
                        changed = true;
                    }
                    if (changed) scheduleUnderlyingRefresh();
                    return;
                }
                PhysicalNetworkEntry entry = physicalNetworks.computeIfAbsent(network, k -> new PhysicalNetworkEntry());
                if (!Objects.equals(entry.caps, caps)) {
                    entry.caps = caps;
                    scheduleUnderlyingRefresh();
                }
            }

            @Override public void onLinkPropertiesChanged(Network network, LinkProperties link) {
                if (link == null || link.getInterfaceName() == null) {
                    PhysicalNetworkEntry entry = physicalNetworks.get(network);
                    if (entry != null && (entry.link != null || entry.parsed != null)) {
                        entry.link = null;
                        entry.parsed = null;
                        scheduleUnderlyingRefresh();
                    }
                    return;
                }
                PhysicalNetworkEntry entry = physicalNetworks.computeIfAbsent(network, k -> new PhysicalNetworkEntry());
                if (!Objects.equals(entry.link, link)) {
                    entry.link = link;
                    entry.parsed = parseLinkProperties(link);
                    scheduleUnderlyingRefresh();
                }
            }

            @Override public void onLost(Network network) {
                boolean changed = physicalNetworks.remove(network) != null;
                if (network.equals(defaultPhysicalNetwork)) {
                    defaultPhysicalNetwork = null;
                    changed = true;
                }
                if (changed) scheduleUnderlyingRefresh();
            }
        };
        try {
            // Serialize the initial seed with these callbacks. On retry replace
            // stale data from before registration with the current networks.
            manager.registerNetworkCallback(physicalInternetRequest(), physicalCb, main);
            physicalNetworkCallback = physicalCb;
            physicalNetworks.clear();
            seedInitialActiveNetwork(manager);
            scheduleUnderlyingRefresh();
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not register physical network callback", e);
        }
    }

    private void seedInitialActiveNetwork(ConnectivityManager manager) {
        try {
            Network active = manager.getActiveNetwork();
            if (active == null) return;
            NetworkCapabilities caps = manager.getNetworkCapabilities(active);
            // Check physical capability BEFORE touching getLinkProperties so we
            // never fetch a large VPN LinkProperties parcel over Binder.
            if (!isPhysicalInternet(caps)) return;
            if (defaultPhysicalNetwork == null) defaultPhysicalNetwork = active;
            PhysicalNetworkEntry entry = physicalNetworks.computeIfAbsent(active, k -> new PhysicalNetworkEntry());
            entry.caps = caps;
            LinkProperties link = manager.getLinkProperties(active);
            if (link != null && link.getInterfaceName() != null) {
                entry.link = link;
                entry.parsed = parseLinkProperties(link);
            }
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not seed initial active network snapshot", e);
        }
    }

    private void unregisterNetworkCallbacks() {
        ConnectivityManager manager = getSystemService(ConnectivityManager.class);
        if (manager != null) {
            if (defaultNetworkCallback != null) {
                try {
                    manager.unregisterNetworkCallback(defaultNetworkCallback);
                } catch (RuntimeException ignored) {
                }
                defaultNetworkCallback = null;
            }
            if (physicalNetworkCallback != null) {
                try {
                    manager.unregisterNetworkCallback(physicalNetworkCallback);
                } catch (RuntimeException ignored) {
                }
                physicalNetworkCallback = null;
            }
        }
        physicalNetworks.clear();
        defaultPhysicalNetwork = null;
    }

    private void scheduleUnderlyingRefresh() {
        // The core starts before the tunnel opens. Wake it independently of
        // setUnderlyingNetworks and the single worker running connectVPN.
        if (!destroyed && backendStarted && !main.hasCallbacks(notifyNetworkChange)) {
            main.postDelayed(notifyNetworkChange, 100);
        }
        scheduleUnderlyingRefresh(300);
    }

    private void scheduleUnderlyingRefresh(int delayMs) {
        if (destroyed || disconnecting || !isTunnelOpen()) return;
        if (!underlyingRefreshPending.compareAndSet(false, true)) return;
        if (!main.postDelayed(applyNetworkChange, delayMs)) {
            underlyingRefreshPending.set(false);
        }
    }

    private static int resolveInterfaceIndex(String interfaceName) {
        if (interfaceName == null || interfaceName.isEmpty()) return 0;
        try {
            NetworkInterface iface = NetworkInterface.getByName(interfaceName);
            return iface != null ? iface.getIndex() : 0;
        } catch (Exception e) {
            return 0;
        }
    }

    private static ParsedLink parseLinkProperties(LinkProperties link) {
        String ifaceName = link.getInterfaceName();
        if (ifaceName == null || ifaceName.isEmpty()) return null;
        ArrayList<String> addresses = new ArrayList<>();
        for (LinkAddress addr : link.getLinkAddresses()) {
            if (addr != null && addr.getAddress() != null) {
                addresses.add(address(addr.getAddress()) + "/" + addr.getPrefixLength());
            }
        }
        ArrayList<String> dns = new ArrayList<>();
        for (InetAddress server : link.getDnsServers()) {
            if (server != null) dns.add(address(server));
        }
        ArrayList<String> gateways = new ArrayList<>();
        for (RouteInfo route : link.getRoutes()) {
            if (route == null) continue;
            InetAddress gateway = route.getGateway();
            if (route.isDefaultRoute() && gateway != null && !gateway.isAnyLocalAddress()) {
                gateways.add(address(gateway));
            }
        }
        return new ParsedLink(
                ifaceName,
                Collections.unmodifiableList(addresses),
                Collections.unmodifiableList(dns),
                Collections.unmodifiableList(gateways),
                Build.VERSION.SDK_INT >= 30 ? link.getNat64Prefix() : null);
    }

    private static boolean isPhysicalInternet(NetworkCapabilities caps) {
        return caps != null
                && caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                && !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN);
    }

    void observe(Listener observer) {
        listener = observer;
        publish();
    }

    void removeObserver(Listener observer) {
        if (listener == observer) listener = null;
    }

    private String appShell() {
        return getPackageName().endsWith(".flutter") ? "flutter" : "webview";
    }

    private boolean installApk(String path) {
        if (path == null || path.isEmpty()) return false;
        final File target;
        try {
            File updates = ApkUpdateProvider.updatesDir(this);
            target = new File(path).getCanonicalFile();
            if (!updates.equals(target.getParentFile())
                    || !target.isFile()
                    || !target.getName().toLowerCase(Locale.ROOT).endsWith(".apk")) {
                Log.w(TAG, "Rejected APK install outside updates directory");
                return false;
            }
        } catch (IOException e) {
            Log.w(TAG, "Could not resolve staged APK path", e);
            return false;
        }
        // Only the Go worker waits. Opening permission settings is not an install.
        if (Looper.myLooper() == Looper.getMainLooper()) return false;
        Uri uri = ApkUpdateProvider.uriForFile(this, target);
        Intent installIntent = new Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, ApkUpdateProvider.MIME_TYPE)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        CompletableFuture<Boolean> result = new CompletableFuture<>();
        if (!main.post(() -> {
            if (result.isDone() || listener == null || !target.isFile()) {
                result.complete(false);
                return;
            }
            installResult = result;
            listener.requestInstall(installIntent, result);
        })) return false;
        try {
            return result.get(60, TimeUnit.SECONDS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return false;
        } catch (ExecutionException | TimeoutException e) {
            Log.w(TAG, "Android installation request did not complete", e);
            return false;
        } finally {
            result.complete(false);
            main.post(() -> {
                if (installResult == result) installResult = null;
            });
        }
    }

    void retryBackend() {
        WORK.execute(() -> {
            if (!backendStarted) {
                setMessage("Starting local management", generation.get());
                ensureBackend();
            }
        });
    }

    private void ensureBackend() {
        if (backendStarted) return;
        try {
            System.loadLibrary("ackwrap");
        } catch (LinkageError e) {
            Log.e(TAG, "Could not load the Ackwrap backend", e);
            setMessage("Could not load the Ackwrap backend", generation.get());
            return;
        }
        try {
            JSONObject result = new JSONObject(startBackend(new File(getFilesDir(), "ackwrap").getAbsolutePath()));
            if (result.has("error")) {
                stopBackend();
                setMessage(result.getString("error"), generation.get());
                return;
            }
            String address = result.getString("endpoint");
            String credential = result.getString("token");
            backendStarted = true;
            main.post(() -> {
                endpoint = address;
                token = credential;
                if (!enabled && (!isTunnelOpen() || hasMeshOnlyTunnel())) {
                    message = "VPN disconnected";
                }
                publish();
            });
        } catch (Exception e) {
            stopBackend();
            Log.e(TAG, "Could not start local management", e);
            setMessage("Could not start local management", generation.get());
        }
    }

    synchronized boolean consumeAutoConnect() {
        if (autoConnectHandled || destroyed || disconnecting || enabled || (isTunnelOpen() && !meshOnlyTunnel) || !backendStarted) {
            return false;
        }
        autoConnectHandled = true;
        try {
            SharedPreferences prefs = getSharedPreferences(VPN_PREFS, MODE_PRIVATE);
            if (!prefs.getBoolean(KEY_VPN_DESIRED, false)) {
                return false;
            }
            long now = System.currentTimeMillis();
            long lastAuto = prefs.getLong(KEY_LAST_AUTO_CONNECT_MS, 0L);
            if (lastAuto > 0L && now >= lastAuto && (now - lastAuto) < AUTO_CONNECT_COOLDOWN_MS) {
                Log.w(TAG, "Skipping VPN auto-resume after rapid crash within cooldown");
                prefs.edit()
                        .putBoolean(KEY_VPN_DESIRED, false)
                        .putLong(KEY_LAST_AUTO_CONNECT_MS, 0L)
                        .commit();
                return false;
            }
            // Disarm desired state while connecting so a native crash inside
            // connectVPN cannot loop; re-arm once the tunnel is established.
            prefs.edit()
                    .putBoolean(KEY_VPN_DESIRED, false)
                    .putLong(KEY_LAST_AUTO_CONNECT_MS, now)
                    .commit();
            return true;
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not read VPN auto-resume state", e);
            return false;
        }
    }

    void clearDesiredVpn() {
        try {
            getSharedPreferences(VPN_PREFS, MODE_PRIVATE)
                    .edit()
                    .putBoolean(KEY_VPN_DESIRED, false)
                    .putLong(KEY_LAST_AUTO_CONNECT_MS, 0L)
                    .commit();
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not clear VPN desired state", e);
        }
    }

    private void recordVpnConnected(boolean autoResume) {
        try {
            SharedPreferences.Editor editor = getSharedPreferences(VPN_PREFS, MODE_PRIVATE)
                    .edit()
                    .putBoolean(KEY_VPN_DESIRED, true);
            if (!autoResume) {
                editor.putLong(KEY_LAST_AUTO_CONNECT_MS, 0L);
            }
            editor.commit();
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not persist VPN connected state", e);
        }
    }

    private void connect(int startId, int gen, boolean autoResume) {
        ensureBackend();
        if (generation.get() != gen) return;
        if (!backendStarted) {
            finishDisconnect(startId, gen, "VPN_BACKEND_FAILED");
            return;
        }
        Intent permRequest;
        try {
            permRequest = prepare(this);
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not verify VPN permission", e);
            disconnect(startId, gen, "VPN_PERMISSION_REQUIRED");
            return;
        }
        if (permRequest != null) {
            disconnect(startId, gen, "VPN_PERMISSION_REQUIRED");
            return;
        }
        readyGeneration = -1;
        enabled = true;
        setMessage("Connecting VPN", gen);
        String failure = connectVPN();
        boolean restoring = failure != null && meshResumePending();
        synchronized (this) {
            if (generation.get() != gen) return;
            if (failure == null && isTunnelOpen() && !meshOnlyTunnel) {
                readyGeneration = gen;
                recordVpnConnected(autoResume);
                setMessage("VPN connected", gen);
                return;
            }
            enabled = false;
            if (restoring) restoringMeshGeneration = gen;
        }
        if (restoring) {
            clearDesiredVpn();
            setMessage(failure, gen);
            checkMeshResume(startId, gen, failure);
            return;
        }
        // The backend rolls back only the proxy if its TUN did not open.
        finishDisconnect(startId, gen, failure == null ? "VPN_NO_TUNNEL" : failure);
    }

    // Keep the foreground service for the whole saved-profile retry window.
    // Yield WORK between checks so disconnect, revoke and shutdown can cancel
    // the Go attempt. A superseded check must not stop a new VPN generation.
    private void checkMeshResume(int startId, int gen, String failure) {
        main.postDelayed(() -> WORK.execute(() -> {
            if (destroyed || generation.get() != gen) return;
            if (meshResumePending()) {
                checkMeshResume(startId, gen, failure);
            } else {
                finishDisconnect(startId, gen, failure);
            }
        }), 500);
    }

    private void disconnect(int startId, int gen, String reason) {
        disconnecting = true;
        WORK.execute(() -> {
            try {
                if (generation.get() != gen) return;
                enabled = false;
                String failure = backendStarted ? disconnectVPN() : null;
                finishDisconnect(startId, gen, failure == null ? reason : "VPN_DISCONNECT_FAILED");
            } finally {
                if (generation.get() == gen) {
                    disconnecting = false;
                }
            }
        });
    }

    private synchronized boolean hasMeshOnlyTunnel() {
        return meshOnlyTunnel && isTunnelOpen();
    }

    private synchronized void finishDisconnect(int startId, int gen, String text) {
        if (generation.get() != gen) return;
        restoringMeshGeneration = -1;
        clearDesiredVpn();
        enabled = false;
        // A failed core start can leave the independent AckTier routes live.
        // Explicit disconnect and permission revocation still close both.
        if (disconnecting || !hasMeshOnlyTunnel()) closeTunnel();
        main.post(() -> {
            if (generation.get() != gen) return;
            message = text;
            if (hasMeshOnlyTunnel()) {
                updateNotification(text);
                publish();
                return;
            }
            try {
                if (startId == 0 || stopSelfResult(startId)) stopForeground(STOP_FOREGROUND_REMOVE);
                if (startId == 0) stopSelf();
            } catch (RuntimeException e) {
                Log.w(TAG, "Could not stop foreground state cleanly", e);
            }
            publish();
        });
    }

    private void setMessage(String text, int gen) {
        main.post(() -> {
            if (generation.get() != gen) return;
            message = text;
            updateNotification(text);
            publish();
        });
    }

    private void updateNotification(String text) {
        boolean restoring = restoringMeshGeneration == generation.get();
        if (!isTunnelOpen() && !restoring) return;
        try {
            NotificationManager nm = getSystemService(NotificationManager.class);
            if (hasMeshOnlyTunnel()) text = getString(R.string.vpn_mesh_only);
            else if (restoring) text = getString(R.string.vpn_mesh_restoring);
            if (nm != null) nm.notify(NOTIFICATION, notification(text));
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not update VPN notification", e);
        }
    }

    private void publish() {
        boolean active = readyGeneration == generation.get() && isTunnelOpen() && "VPN connected".equals(message);
        if (listener != null) listener.update(endpoint, token, active, message);
    }

    private boolean isTunnelOpen() { return tunnel != null; }

    // Called from Go on attached native threads. The descriptor stays owned by
    // this service until closeTunnel; the Go core duplicates it.
    private synchronized int openTunnel(String settings) {
        if (settings == null || destroyed || disconnecting) return -1;
        try {
            if (prepare(this) != null) return -1;
        } catch (RuntimeException e) {
            Log.w(TAG, "VPN preparation check failed in openTunnel", e);
            return -1;
        }
        try {
            JSONObject options = new JSONObject(settings);
            boolean splitOnly = options.optBoolean("split_only", false);
            if (!enabled && !splitOnly) return -1;
            if (tunnel != null && settings.equals(tunnelSettings)) {
                syncUnderlyingNetworkLocked(selectBestUnderlyingNetwork());
                return tunnel.getFd();
            }
            Builder builder = new Builder().setSession("Ackwrap").setMtu(options.getInt("mtu"));
            JSONArray addresses = options.getJSONArray("addresses");
            for (int i = 0; i < addresses.length(); i++) {
                String[] prefix = addresses.getString(i).split("/", 2);
                builder.addAddress(prefix[0], Integer.parseInt(prefix[1]));
            }
            JSONArray routes = options.getJSONArray("routes");
            for (int i = 0; i < routes.length(); i++) {
                String[] prefix = routes.getString(i).split("/", 2);
                builder.addRoute(prefix[0], Integer.parseInt(prefix[1]));
            }
            JSONArray exclusions = options.optJSONArray("exclude_routes");
            if (exclusions != null && exclusions.length() > 0) {
                // Never establish the default route without its exclusions.
                if (Build.VERSION.SDK_INT < 33) return -2;
                for (int i = 0; i < exclusions.length(); i++) {
                    String[] prefix = exclusions.getString(i).split("/", 2);
                    builder.excludeRoute(new IpPrefix(InetAddress.getByName(prefix[0]), Integer.parseInt(prefix[1])));
                }
            }
            JSONArray dns = options.optJSONArray("dns");
            for (int i = 0; dns != null && i < dns.length(); i++) builder.addDnsServer(dns.getString(i));
            JSONArray include = options.optJSONArray("include_packages");
            if (include != null && include.length() > 0) {
                int addedAllowed = 0;
                for (int i = 0; i < include.length(); i++) {
                    String pkg = include.optString(i, "").trim();
                    if (pkg.isEmpty()) continue;
                    try {
                        builder.addAllowedApplication(pkg);
                        addedAllowed++;
                    } catch (PackageManager.NameNotFoundException ignored) {
                        Log.w(TAG, "Skipping uninstalled package in include_packages");
                    }
                }
                if (addedAllowed == 0) {
                    Log.w(TAG, "None of the configured include_packages are installed");
                    return -1;
                }
            }
            JSONArray exclude = options.optJSONArray("exclude_packages");
            for (int i = 0; exclude != null && i < exclude.length(); i++) {
                String pkg = exclude.optString(i, "").trim();
                if (pkg.isEmpty()) continue;
                try {
                    builder.addDisallowedApplication(pkg);
                } catch (PackageManager.NameNotFoundException ignored) {
                    Log.w(TAG, "Skipping uninstalled package in exclude_packages");
                }
            }
            Network underlying = selectBestUnderlyingNetwork();
            builder.setUnderlyingNetworks(underlying != null ? new Network[]{underlying} : null);
            ParcelFileDescriptor next = builder.establish();
            if (next != null) {
                if (destroyed || disconnecting) {
                    next.close();
                    return -1;
                }
                ParcelFileDescriptor previous = tunnel;
                tunnel = next;
                tunnelSettings = settings;
                meshOnlyTunnel = splitOnly;
                appliedUnderlyingNetwork = underlying;
                underlyingApplied = true;
                if (previous != null) {
                    try {
                        previous.close();
                    } catch (IOException e) {
                        Log.w(TAG, "Could not close replaced VPN descriptor", e);
                    }
                }
                if (splitOnly) {
                    // During startup the mesh may finish first. Leave the pending
                    // connect enabled so the full tunnel can still replace it.
                    if (enabled && readyGeneration != -1) {
                        clearDesiredVpn();
                        enabled = false;
                        int owner = readyGeneration;
                        readyGeneration = -1;
                        if (generation.compareAndSet(owner, owner + 1)) {
                            setMessage("VPN disconnected", owner + 1);
                        }
                    } else if (!enabled && restoringMeshGeneration != generation.get()) {
                        try {
                            startForegroundService(new Intent(this, AckwrapVpnService.class));
                            startForeground(NOTIFICATION, notification(getString(R.string.vpn_mesh_only)));
                        } catch (RuntimeException e) {
                            Log.w(TAG, "Could not promote VPN service for split tunnel", e);
                        }
                    }
                }
                return next.getFd();
            }
            return -1;
        } catch (Exception e) {
            Log.e(TAG, "System rejected the VPN settings", e);
            return -1;
        }
    }

    private boolean protectSocket(int fd) {
        try {
            return !disconnecting && (enabled || tunnel != null) && protect(fd);
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not protect socket from VPN", e);
            return false;
        }
    }

    private Network resolveTrackedDefaultPhysicalNetwork() {
        Network tracked = defaultPhysicalNetwork;
        if (tracked == null) return null;
        PhysicalNetworkEntry entry = physicalNetworks.get(tracked);
        if (entry != null && isPhysicalInternet(entry.caps)) {
            return tracked;
        }
        return null;
    }

    private static int transportBasePriority(NetworkCapabilities caps) {
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) return 0;
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) return 1;
        if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) return 2;
        return 3;
    }

    private static int effectiveNetworkPriority(Network network, NetworkCapabilities caps, Network trackedDefault) {
        int base = transportBasePriority(caps);
        boolean isDefault = network.equals(trackedDefault);
        boolean validated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED);
        if (validated) {
            return isDefault ? -1 : base;
        }
        return isDefault ? 9 : (10 + base);
    }

    private Network selectBestUnderlyingNetwork() {
        Network trackedDefault = resolveTrackedDefaultPhysicalNetwork();
        Network best = null;
        int bestPriority = Integer.MAX_VALUE;
        for (Map.Entry<Network, PhysicalNetworkEntry> item : physicalNetworks.entrySet()) {
            Network network = item.getKey();
            PhysicalNetworkEntry entry = item.getValue();
            NetworkCapabilities caps = entry.caps;
            ParsedLink parsed = entry.parsed;
            if (!isPhysicalInternet(caps) || parsed == null) continue;
            int priority = effectiveNetworkPriority(network, caps, trackedDefault);
            if (priority < bestPriority) {
                bestPriority = priority;
                best = network;
            }
        }
        return best;
    }

    private synchronized void refreshUnderlyingNetwork() {
        if (destroyed || !isTunnelOpen() || disconnecting) return;
        syncUnderlyingNetworkLocked(selectBestUnderlyingNetwork());
    }

    private void syncUnderlyingNetworkLocked(Network underlying) {
        if (!isTunnelOpen() || disconnecting) return;
        if (underlyingApplied && Objects.equals(appliedUnderlyingNetwork, underlying)) return;
        try {
            if (setUnderlyingNetworks(underlying != null ? new Network[]{underlying} : null)) {
                appliedUnderlyingNetwork = underlying;
                underlyingApplied = true;
                return;
            }
            Log.w(TAG, "System rejected underlying network change");
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not update underlying network", e);
        }
        scheduleUnderlyingRefresh(3000);
    }

    private String networkSnapshot() {
        Network trackedDefault = resolveTrackedDefaultPhysicalNetwork();
        ArrayList<JSONObject> networks = new ArrayList<>();
        try {
            for (Map.Entry<Network, PhysicalNetworkEntry> item : physicalNetworks.entrySet()) {
                Network network = item.getKey();
                PhysicalNetworkEntry entry = item.getValue();
                NetworkCapabilities caps = entry.caps;
                ParsedLink parsed = entry.parsed;
                if (!isPhysicalInternet(caps)) continue;
                String transport = "other";
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) {
                    transport = "ethernet";
                } else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                    transport = "wifi";
                } else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
                    transport = "cellular";
                }
                int priority = effectiveNetworkPriority(network, caps, trackedDefault);
                JSONObject snapshot = new JSONObject()
                        .put("priority", priority)
                        .put("transport", transport)
                        .put("metered", !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED));
                // Capabilities can precede LinkProperties and the kernel index.
                // Let the Go monitor retry those networks, reserving [] for loss.
                if (parsed != null) {
                    snapshot.put("name", parsed.interfaceName)
                            .put("index", resolveInterfaceIndex(parsed.interfaceName))
                            .put("addresses", new JSONArray(parsed.addresses))
                            .put("dns", new JSONArray(parsed.dns))
                            .put("gateways", new JSONArray(parsed.gateways));
                    if (parsed.nat64Prefix != null) {
                        snapshot.put("nat64_prefix", parsed.nat64Prefix.toString());
                    }
                }
                networks.add(snapshot);
            }
            networks.sort(Comparator.comparingInt(network -> network.optInt("priority")));
            return new JSONArray(networks).toString();
        } catch (Exception e) {
            Log.w(TAG, "Could not read cached physical network interfaces", e);
            return null;
        }
    }

    private static String address(InetAddress addr) {
        return addr.getHostAddress().split("%", 2)[0];
    }

    private synchronized boolean closeTunnel() {
        meshOnlyTunnel = false;
        tunnelSettings = null;
        appliedUnderlyingNetwork = null;
        underlyingApplied = false;
        if (tunnel == null) return true;
        int owner = readyGeneration;
        readyGeneration = -1;
        ParcelFileDescriptor previous = tunnel;
        tunnel = null;
        boolean closed = true;
        try {
            previous.close();
        } catch (IOException e) {
            Log.e(TAG, "Could not close VPN descriptor", e);
            closed = false;
        }
        if (enabled && owner != -1 && generation.compareAndSet(owner, owner + 1)) {
            stopUnsolicitedTunnelSession(owner + 1);
        } else if (!enabled && !disconnecting && restoringMeshGeneration != generation.get()) {
            int currentGen = generation.get();
            main.post(() -> {
                if (generation.get() != currentGen || isTunnelOpen() || enabled) return;
                stopForeground(STOP_FOREGROUND_REMOVE);
                stopSelf();
            });
        }
        return closed;
    }

    private void stopUnsolicitedTunnelSession(int gen) {
        clearDesiredVpn();
        enabled = false;
        main.post(() -> {
            if (generation.get() != gen) return;
            message = "VPN disconnected";
            stopForeground(STOP_FOREGROUND_REMOVE);
            stopSelf();
            publish();
        });
    }

    private Notification notification(String text) {
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class), PendingIntent.FLAG_IMMUTABLE);
        PendingIntent stop = PendingIntent.getService(this, 0, new Intent(this, AckwrapVpnService.class).setAction(DISCONNECT),
                PendingIntent.FLAG_IMMUTABLE);
        return new Notification.Builder(this, CHANNEL)
                .setSmallIcon(R.drawable.ic_vpn_notification)
                .setContentTitle(getString(R.string.vpn_notification_title))
                .setContentText(localizeNotificationText(text))
                .setContentIntent(open)
                .setOngoing(true)
                .addAction(new Notification.Action.Builder(null, getString(R.string.vpn_notification_disconnect), stop).build())
                .build();
    }

    private String localizeNotificationText(String text) {
        if ("VPN connected".equals(text)) return getString(R.string.vpn_connected);
        if ("Connecting VPN".equals(text)) return getString(R.string.vpn_connecting);
        if ("VPN disconnected".equals(text)) return getString(R.string.vpn_disconnected);
        return text;
    }
}
