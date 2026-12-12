package org.ackwrap.mobile;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.Intent;
import android.net.ConnectivityManager;
import android.net.LinkAddress;
import android.net.LinkProperties;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.RouteInfo;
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
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

public final class AckwrapVpnService extends VpnService {
    static final String CONNECT = "org.ackwrap.mobile.CONNECT";
    static final String DISCONNECT = "org.ackwrap.mobile.DISCONNECT";
    private static final String TAG = "AckwrapVpn";
    private static final String CHANNEL = "ackwrap_vpn";
    private static final int NOTIFICATION = 1;
    private static final ExecutorService WORK = Executors.newSingleThreadExecutor();

    interface Listener {
        void update(String endpoint, String token, boolean active, String message);
    }

    final class LocalBinder extends Binder {
        AckwrapVpnService service() { return AckwrapVpnService.this; }
    }

    private final Handler main = new Handler(Looper.getMainLooper());
    private final LocalBinder binder = new LocalBinder();
    private Listener listener;
    private String endpoint;
    private String token;
    private String message = "Starting local management";
    private boolean backendStarted;
    private volatile boolean enabled;
    private volatile ParcelFileDescriptor tunnel;

    private native String startBackend(String path);
    private native String connectVPN();
    private native String disconnectVPN();
    private native String stopBackend();

    @Override public void onCreate() {
        super.onCreate();
        getSystemService(NotificationManager.class).createNotificationChannel(
                new NotificationChannel(CHANNEL, "Ackwrap VPN", NotificationManager.IMPORTANCE_LOW));
        WORK.execute(this::ensureBackend);
    }

    @Override public IBinder onBind(Intent intent) {
        return SERVICE_INTERFACE.equals(intent.getAction()) ? super.onBind(intent) : binder;
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        String action = intent == null ? null : intent.getAction();
        if (CONNECT.equals(action)) {
            startForeground(NOTIFICATION, notification("Connecting VPN"));
            WORK.execute(() -> connect(startId));
        } else if (DISCONNECT.equals(action)) {
            disconnect(startId, "VPN disconnected");
        }
        return START_NOT_STICKY;
    }

    @Override public void onRevoke() {
        enabled = false;
        main.post(() -> disconnect(0, "VPN permission revoked"));
    }

    @Override public void onDestroy() {
        listener = null;
        enabled = false;
        WORK.execute(() -> {
            String failure = backendStarted ? stopBackend() : null;
            if (failure != null) Log.e(TAG, failure);
            closeTunnel();
        });
        super.onDestroy();
    }

    void observe(Listener observer) {
        listener = observer;
        publish();
    }

    void removeObserver(Listener observer) {
        if (listener == observer) listener = null;
    }

    void retryBackend() {
        WORK.execute(() -> {
            if (!backendStarted) {
                setMessage("Starting local management");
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
            setMessage("Could not load the Ackwrap backend");
            return;
        }
        try {
            JSONObject result = new JSONObject(startBackend(new File(getFilesDir(), "ackwrap").getAbsolutePath()));
            if (result.has("error")) {
                stopBackend();
                setMessage(result.getString("error"));
                return;
            }
            String address = result.getString("endpoint");
            String credential = result.getString("token");
            backendStarted = true;
            main.post(() -> {
                endpoint = address;
                token = credential;
                message = "VPN disconnected";
                publish();
            });
        } catch (Exception e) {
            stopBackend();
            Log.e(TAG, "Could not start local management", e);
            setMessage("Could not start local management");
        }
    }

    private void connect(int startId) {
        ensureBackend();
        if (!backendStarted || prepare(this) != null) {
            finishDisconnect(startId, "Could not start VPN; check system permission");
            return;
        }
        enabled = true;
        setMessage("Connecting VPN");
        String failure = connectVPN();
        if (failure != null) {
            enabled = false;
            finishDisconnect(startId, failure);
            return;
        }
        setMessage("VPN connected");
    }

    private void disconnect(int startId, String reason) {
        WORK.execute(() -> {
            enabled = false;
            String failure = backendStarted ? disconnectVPN() : null;
            finishDisconnect(startId, failure == null ? reason : failure);
        });
    }

    private void finishDisconnect(int startId, String text) {
        closeTunnel();
        main.post(() -> {
            message = text;
            if (startId == 0 || stopSelfResult(startId)) stopForeground(STOP_FOREGROUND_REMOVE);
            if (startId == 0) stopSelf();
            publish();
        });
    }

    private void setMessage(String text) {
        main.post(() -> {
            message = text;
            if (isTunnelOpen()) {
                getSystemService(NotificationManager.class).notify(NOTIFICATION, notification(text));
            }
            publish();
        });
    }

    private void publish() {
        if (listener != null) listener.update(endpoint, token, isTunnelOpen(), message);
    }

    private boolean isTunnelOpen() { return tunnel != null; }

    // Called from Go on attached native threads. The descriptor stays owned by
    // this service until closeTunnel; the Go core duplicates it.
    private synchronized int openTunnel(String settings) {
        if (!enabled || prepare(this) != null || tunnel != null) return -1;
        try {
            JSONObject options = new JSONObject(settings);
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
            for (int i = 0; include != null && i < include.length(); i++) {
                builder.addAllowedApplication(include.getString(i));
            }
            JSONArray exclude = options.optJSONArray("exclude_packages");
            for (int i = 0; exclude != null && i < exclude.length(); i++) {
                builder.addDisallowedApplication(exclude.getString(i));
            }
            tunnel = builder.establish();
            if (tunnel != null) {
                setMessage("VPN connected");
                return tunnel.getFd();
            }
            return -1;
        } catch (Exception e) {
            Log.e(TAG, "System rejected the VPN settings", e);
            return -1;
        }
    }

    private boolean protectSocket(int fd) { return enabled && protect(fd); }

    private String networkSnapshot() {
        ConnectivityManager manager = getSystemService(ConnectivityManager.class);
        Network current = manager.getActiveNetwork();
        ArrayList<JSONObject> networks = new ArrayList<>();
        try {
            for (Network network : manager.getAllNetworks()) {
                NetworkCapabilities caps = manager.getNetworkCapabilities(network);
                LinkProperties link = manager.getLinkProperties(network);
                if (caps == null || link == null || link.getInterfaceName() == null
                        || !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                        || caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue;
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
                int priority = 3;
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) {
                    transport = "ethernet";
                    priority = 0;
                } else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) {
                    transport = "wifi";
                    priority = 1;
                } else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR)) {
                    transport = "cellular";
                    priority = 2;
                }
                networks.add(new JSONObject()
                        .put("priority", network.equals(current) ? -1 : priority)
                        .put("name", iface.getName()).put("index", iface.getIndex())
                        .put("addresses", addresses).put("dns", dns).put("gateways", gateways)
                        .put("transport", transport)
                        .put("metered", !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)));
            }
            networks.sort(Comparator.comparingInt(network -> network.optInt("priority")));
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
        if (tunnel == null) return true;
        ParcelFileDescriptor previous = tunnel;
        tunnel = null;
        try {
            previous.close();
            setMessage("VPN disconnected");
            return true;
        } catch (IOException e) {
            Log.e(TAG, "Could not close VPN descriptor", e);
            return false;
        }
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
