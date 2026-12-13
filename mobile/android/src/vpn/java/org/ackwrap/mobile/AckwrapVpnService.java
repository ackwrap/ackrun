package org.ackwrap.mobile;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.net.ConnectivityManager;
import android.net.LinkAddress;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import android.net.RouteInfo;
import android.net.Uri;
import android.net.VpnService;
import android.os.Binder;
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
import java.util.Comparator;
import java.util.Locale;
import java.util.Objects;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.TimeoutException;
import java.util.concurrent.atomic.AtomicInteger;

public final class AckwrapVpnService extends VpnService {
    static final String CONNECT = "org.ackwrap.mobile.CONNECT";
    static final String DISCONNECT = "org.ackwrap.mobile.DISCONNECT";
    private static final String TAG = "AckwrapVpn";
    private static final String CHANNEL = "ackwrap_vpn";
    private static final int NOTIFICATION = 1;
    private static final ExecutorService WORK = Executors.newSingleThreadExecutor();

    interface Listener {
        void update(String endpoint, String token, boolean active, String message);
        void requestInstall(Intent intent, CompletableFuture<Boolean> result);
    }

    final class LocalBinder extends Binder {
        AckwrapVpnService service() { return AckwrapVpnService.this; }
    }

    private final Handler main = new Handler(Looper.getMainLooper());
    private final LocalBinder binder = new LocalBinder();
    private final AtomicInteger generation = new AtomicInteger();
    private Listener listener;
    private String endpoint;
    private String token;
    private String message = "Starting local management";
    private boolean backendStarted;
    private volatile boolean enabled;
    private volatile boolean disconnecting;
    // A descriptor can exist while the Go core is still starting. Only a
    // completed connection owns unsolicited shutdown notifications.
    private volatile int readyGeneration = -1;
    private volatile ParcelFileDescriptor tunnel;
    private String tunnelSettings;
    private volatile Network defaultPhysicalNetwork;
    private Network appliedUnderlyingNetwork;
    private boolean underlyingApplied;
    private ConnectivityManager.NetworkCallback defaultNetworkCallback;
    private ConnectivityManager.NetworkCallback physicalNetworkCallback;
    private CompletableFuture<Boolean> installResult;

    private native String startBackend(String path);
    private native String connectVPN();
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
        if (CONNECT.equals(action)) {
            int gen = generation.incrementAndGet();
            disconnecting = false;
            startForeground(NOTIFICATION, notification("Connecting VPN"));
            WORK.execute(() -> connect(startId, gen));
        } else if (DISCONNECT.equals(action)) {
            int gen = generation.incrementAndGet();
            disconnect(startId, gen, "VPN disconnected");
        }
        return START_NOT_STICKY;
    }

    @Override public void onRevoke() {
        int gen = generation.incrementAndGet();
        enabled = false;
        disconnect(0, gen, "VPN permission revoked");
    }

    @Override public void onDestroy() {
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
        ConnectivityManager manager = getSystemService(ConnectivityManager.class);
        if (manager == null) return;
        Network active = manager.getActiveNetwork();
        if (active != null) {
            NetworkCapabilities caps = manager.getNetworkCapabilities(active);
            if (isPhysicalInternet(caps)) {
                defaultPhysicalNetwork = active;
            }
        }
        ConnectivityManager.NetworkCallback defaultCb = new ConnectivityManager.NetworkCallback() {
            @Override public void onAvailable(Network network) {
                NetworkCapabilities caps = manager.getNetworkCapabilities(network);
                if (caps != null && !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
                    defaultPhysicalNetwork = network;
                    refreshUnderlyingNetwork();
                }
            }

            @Override public void onCapabilitiesChanged(Network network, NetworkCapabilities caps) {
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
                    if (network.equals(defaultPhysicalNetwork)) {
                        defaultPhysicalNetwork = null;
                        refreshUnderlyingNetwork();
                    }
                    return;
                }
                if (caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) {
                    defaultPhysicalNetwork = network;
                    refreshUnderlyingNetwork();
                }
            }

            @Override public void onLost(Network network) {
                if (network.equals(defaultPhysicalNetwork)) {
                    defaultPhysicalNetwork = null;
                    refreshUnderlyingNetwork();
                }
            }
        };
        try {
            manager.registerDefaultNetworkCallback(defaultCb);
            defaultNetworkCallback = defaultCb;
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not register default network callback", e);
        }

        ConnectivityManager.NetworkCallback physicalCb = new ConnectivityManager.NetworkCallback() {
            @Override public void onAvailable(Network network) {
                refreshUnderlyingNetwork();
            }

            @Override public void onCapabilitiesChanged(Network network, NetworkCapabilities caps) {
                refreshUnderlyingNetwork();
            }

            @Override public void onLost(Network network) {
                if (network.equals(defaultPhysicalNetwork)) {
                    defaultPhysicalNetwork = null;
                }
                refreshUnderlyingNetwork();
            }
        };
        try {
            NetworkRequest request = new NetworkRequest.Builder()
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
                    .build();
            manager.registerNetworkCallback(request, physicalCb);
            physicalNetworkCallback = physicalCb;
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not register physical network callback", e);
        }
    }

    private void unregisterNetworkCallbacks() {
        ConnectivityManager manager = getSystemService(ConnectivityManager.class);
        if (manager == null) return;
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
                if (!isTunnelOpen() && !enabled) {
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

    private void connect(int startId, int gen) {
        ensureBackend();
        if (generation.get() != gen) return;
        if (!backendStarted || prepare(this) != null) {
            finishDisconnect(startId, gen, "Could not start VPN; check system permission");
            return;
        }
        readyGeneration = -1;
        enabled = true;
        setMessage("Connecting VPN", gen);
        String failure = connectVPN();
        synchronized (this) {
            if (generation.get() != gen) return;
            if (failure == null && isTunnelOpen()) {
                readyGeneration = gen;
                setMessage("VPN connected", gen);
                return;
            }
            enabled = false;
        }
        if (failure == null) {
            disconnectVPN();
            failure = "The VPN core started without a system tunnel";
        }
        finishDisconnect(startId, gen, failure);
    }

    private void disconnect(int startId, int gen, String reason) {
        disconnecting = true;
        WORK.execute(() -> {
            try {
                if (generation.get() != gen) return;
                enabled = false;
                String failure = backendStarted ? disconnectVPN() : null;
                finishDisconnect(startId, gen, failure == null ? reason : failure);
            } finally {
                if (generation.get() == gen) {
                    disconnecting = false;
                }
            }
        });
    }

    private void finishDisconnect(int startId, int gen, String text) {
        if (generation.get() != gen) return;
        enabled = false;
        closeTunnel();
        main.post(() -> {
            if (generation.get() != gen) return;
            message = text;
            if (startId == 0 || stopSelfResult(startId)) stopForeground(STOP_FOREGROUND_REMOVE);
            if (startId == 0) stopSelf();
            publish();
        });
    }

    private void setMessage(String text, int gen) {
        main.post(() -> {
            if (generation.get() != gen) return;
            message = text;
            if (isTunnelOpen()) {
                getSystemService(NotificationManager.class).notify(NOTIFICATION, notification(text));
            }
            publish();
        });
    }

    private void publish() {
        boolean active = readyGeneration == generation.get() && isTunnelOpen() && "VPN connected".equals(message);
        if (listener != null) listener.update(endpoint, token, active, message);
    }

    private boolean isTunnelOpen() { return tunnel != null; }

    // Called from Go on attached native threads. The descriptor stays owned by
    // this service until closeTunnel; the Go core duplicates it.
    private synchronized int openTunnel(String settings) {
        if (settings == null || disconnecting || prepare(this) != null) return -1;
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
                ParcelFileDescriptor previous = tunnel;
                tunnel = next;
                tunnelSettings = settings;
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
                    if (enabled) {
                        enabled = false;
                        int owner = readyGeneration;
                        readyGeneration = -1;
                        if (owner != -1 && generation.compareAndSet(owner, owner + 1)) {
                            int nextGen = owner + 1;
                            main.post(() -> {
                                if (generation.get() != nextGen) return;
                                message = "VPN disconnected";
                                publish();
                            });
                        }
                    } else {
                        try {
                            startForegroundService(new Intent(this, AckwrapVpnService.class));
                            startForeground(NOTIFICATION, notification("VPN connected"));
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
        return !disconnecting && (enabled || tunnel != null) && protect(fd);
    }

    private Network resolveTrackedDefaultPhysicalNetwork(ConnectivityManager manager) {
        Network active = manager.getActiveNetwork();
        if (active != null) {
            NetworkCapabilities activeCaps = manager.getNetworkCapabilities(active);
            if (isPhysicalInternet(activeCaps)) {
                defaultPhysicalNetwork = active;
                return active;
            }
        }
        return defaultPhysicalNetwork;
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
        ConnectivityManager manager = getSystemService(ConnectivityManager.class);
        if (manager == null) return null;
        Network trackedDefault = resolveTrackedDefaultPhysicalNetwork(manager);
        Network best = null;
        int bestPriority = Integer.MAX_VALUE;
        for (Network network : manager.getAllNetworks()) {
            NetworkCapabilities caps = manager.getNetworkCapabilities(network);
            LinkProperties link = manager.getLinkProperties(network);
            if (!isPhysicalInternet(caps) || link == null || link.getInterfaceName() == null) continue;
            int priority = effectiveNetworkPriority(network, caps, trackedDefault);
            if (priority < bestPriority) {
                bestPriority = priority;
                best = network;
            }
        }
        return best;
    }

    private synchronized void refreshUnderlyingNetwork() {
        if (!isTunnelOpen()) return;
        syncUnderlyingNetworkLocked(selectBestUnderlyingNetwork());
    }

    private void syncUnderlyingNetworkLocked(Network underlying) {
        if (!isTunnelOpen()) return;
        if (underlyingApplied && Objects.equals(appliedUnderlyingNetwork, underlying)) return;
        try {
            setUnderlyingNetworks(underlying != null ? new Network[]{underlying} : null);
            appliedUnderlyingNetwork = underlying;
            underlyingApplied = true;
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not update underlying network", e);
        }
    }

    private String networkSnapshot() {
        ConnectivityManager manager = getSystemService(ConnectivityManager.class);
        if (manager == null) return null;
        Network trackedDefault = resolveTrackedDefaultPhysicalNetwork(manager);
        ArrayList<JSONObject> networks = new ArrayList<>();
        Network bestUnderlying = null;
        int bestPriority = Integer.MAX_VALUE;
        try {
            for (Network network : manager.getAllNetworks()) {
                NetworkCapabilities caps = manager.getNetworkCapabilities(network);
                LinkProperties link = manager.getLinkProperties(network);
                if (!isPhysicalInternet(caps) || link == null || link.getInterfaceName() == null) continue;
                NetworkInterface iface = NetworkInterface.getByName(link.getInterfaceName());
                if (iface == null) continue;
                JSONArray addresses = new JSONArray();
                for (LinkAddress addr : link.getLinkAddresses()) {
                    addresses.put(address(addr.getAddress()) + "/" + addr.getPrefixLength());
                }
                JSONArray dns = new JSONArray();
                for (InetAddress server : link.getDnsServers()) dns.put(address(server));
                JSONArray gateways = new JSONArray();
                for (RouteInfo route : link.getRoutes()) {
                    InetAddress gateway = route.getGateway();
                    if (route.isDefaultRoute() && gateway != null && !gateway.isAnyLocalAddress()) {
                        gateways.put(address(gateway));
                    }
                }
                String transport = "other";
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) {
                    transport = "ethernet";
                } else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                    transport = "wifi";
                } else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
                    transport = "cellular";
                }
                int priority = effectiveNetworkPriority(network, caps, trackedDefault);
                if (priority < bestPriority) {
                    bestPriority = priority;
                    bestUnderlying = network;
                }
                networks.add(new JSONObject()
                        .put("priority", priority)
                        .put("name", iface.getName()).put("index", iface.getIndex())
                        .put("addresses", addresses).put("dns", dns).put("gateways", gateways)
                        .put("transport", transport)
                        .put("metered", !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)));
            }
            networks.sort(Comparator.comparingInt(network -> network.optInt("priority")));
            synchronized (this) {
                syncUnderlyingNetworkLocked(bestUnderlying);
            }
            return new JSONArray(networks).toString();
        } catch (Exception e) {
            Log.w(TAG, "Could not read underlying network interfaces", e);
            return null;
        }
    }

    private static String address(InetAddress addr) {
        return addr.getHostAddress().split("%", 2)[0];
    }

    private synchronized boolean closeTunnel() {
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
        } else if (!enabled && !disconnecting) {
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
