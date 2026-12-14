package org.ackwrap.mobile;

import android.Manifest;
import android.app.Activity;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.net.VpnService;
import android.net.Uri;
import android.os.Build;
import android.os.IBinder;
import android.provider.Settings;
import android.util.Log;

import java.util.Locale;
import java.util.concurrent.CompletableFuture;

/** One activity's binding to the VPN. Detaching the UI never stops an active tunnel. */
final class VpnClient implements ServiceConnection, AckwrapVpnService.Listener {
    private static final int VPN_PERMISSION = 0x4157;
    private static final int NOTIFICATION_PERMISSION = 0x4158;
    private int installPermissionRequest = 0x4159;
    private Intent pendingInstaller;
    private CompletableFuture<Boolean> pendingResult;
    private final Activity host;
    private final Runnable changed;
    private AckwrapVpnService service;
    private boolean bound;
    private boolean closed;
    private boolean notificationPermissionRequested;
    private boolean autoResumePending;
    private int generation;

    String endpoint;
    String token;
    boolean connected;
    boolean pending;
    String message = "";
    private int errorResource;

    String error() {
        return errorResource == 0 ? "" : host.getString(errorResource);
    }

    // The panel language can differ from Android's and change during a retry.
    String errorFor(String language) {
        if (errorResource == 0) return "";
        Configuration config = new Configuration();
        config.setLocale(Locale.forLanguageTag(language));
        return host.createConfigurationContext(config).getString(errorResource);
    }

    VpnClient(Activity host, Runnable changed) {
        this.host = host;
        this.changed = changed;
    }

    void bind() {
        if (closed || bound) return;
        bound = host.bindService(new Intent(host, AckwrapVpnService.class), this, Context.BIND_AUTO_CREATE);
        if (!bound) fail(R.string.vpn_service_disconnected);
    }

    @Override public void onServiceConnected(ComponentName name, IBinder binder) {
        if (closed) return;
        service = ((AckwrapVpnService.LocalBinder) binder).service();
        service.observe(this);
    }

    @Override public void onServiceDisconnected(ComponentName name) {
        if (closed) return;
        clearInstaller();
        generation++;
        if (service != null) service.removeObserver(this);
        service = null;
        endpoint = null;
        token = null;
        connected = false;
        fail(R.string.vpn_service_disconnected);
    }

    @Override public void onBindingDied(ComponentName name) {
        onServiceDisconnected(name);
    }

    @Override public void onNullBinding(ComponentName name) {
        onServiceDisconnected(name);
    }

    void retry() {
        if (closed) return;
        if (service != null) {
            service.retryBackend();
        } else {
            if (bound) host.unbindService(this);
            bound = false;
            bind();
        }
    }

    @Override public void requestInstall(Intent installer, CompletableFuture<Boolean> result) {
        if (closed || host.isFinishing() || host.isDestroyed() || pendingResult != null) {
            result.complete(false);
            return;
        }
        pendingInstaller = installer;
        pendingResult = result;
        result.whenComplete((ok, error) -> host.runOnUiThread(() -> {
            if (pendingResult == result) clearInstaller();
        }));
        if (result.isDone()) return;
        try {
            if (host.getPackageManager().canRequestPackageInstalls()) {
                finishInstallPermission();
            } else {
                // A timed-out settings screen must not resolve a later retry.
                installPermissionRequest = installPermissionRequest == 0x7fff
                        ? 0x415a : installPermissionRequest + 1;
                host.startActivityForResult(new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:" + host.getPackageName())), installPermissionRequest);
            }
        } catch (RuntimeException e) {
            Log.w("AckwrapVpn", "Could not request install permission", e);
            clearInstaller();
        }
    }

    private void finishInstallPermission() {
        CompletableFuture<Boolean> result = pendingResult;
        if (result == null || result.isDone()) return;
        try {
            if (!closed && !host.isFinishing() && !host.isDestroyed()
                    && host.getPackageManager().canRequestPackageInstalls()) {
                host.startActivity(pendingInstaller);
                result.complete(true);
            }
        } catch (RuntimeException e) {
            Log.w("AckwrapVpn", "Could not launch package installer", e);
        } finally {
            clearInstaller();
        }
    }

    private void clearInstaller() {
        CompletableFuture<Boolean> result = pendingResult;
        pendingInstaller = null;
        pendingResult = null;
        if (result != null) result.complete(false);
    }

    void close() {
        closed = true;
        clearInstaller();
        generation++;
        if (service != null) service.removeObserver(this);
        if (bound) host.unbindService(this);
        service = null;
        bound = false;
        endpoint = token = null;
    }

    @Override public void update(String address, String credential, boolean active, String text) {
        if (closed) return;
        endpoint = address;
        token = credential;
        connected = active;
        pending = "Connecting VPN".equals(text);
        errorResource = 0;
        if ("Starting local management".equals(text)) message = host.getString(R.string.splash_starting);
        else if ("VPN connected".equals(text)) message = host.getString(R.string.vpn_connected);
        else if ("VPN disconnected".equals(text)) message = host.getString(R.string.vpn_disconnected);
        else if (pending) message = host.getString(R.string.vpn_connecting);
        else if (text == null || text.isEmpty()) message = "";
        else {
            errorResource = switch (text) {
                case "NO_ENABLED_NODES" -> R.string.vpn_no_enabled_nodes;
                case "VPN_PERMISSION_REQUIRED" -> R.string.vpn_permission_required;
                case "VPN_PERMISSION_REVOKED" -> R.string.vpn_permission_revoked;
                case "VPN_NO_TUNNEL" -> R.string.vpn_no_tunnel;
                case "VPN_BACKEND_FAILED" -> R.string.vpn_backend_failed;
                case "VPN_DISCONNECT_FAILED" -> R.string.vpn_disconnect_failed;
                default -> endpoint == null ? R.string.vpn_backend_failed : R.string.vpn_connect_failed;
            };
            message = error();
        }
        changed.run();
        if (!closed
                && !host.isFinishing()
                && !host.isDestroyed()
                && endpoint != null
                && !connected
                && !pending
                && service != null
                && service.consumeAutoConnect()) {
            requestConnect(true);
        }
    }

    void setConnected(boolean target) {
        if (closed || host.isFinishing() || endpoint == null || pending) return;
        if (connected == target) {
            changed.run();
            return;
        }
        if (!target) {
            autoResumePending = false;
            if (service != null) service.clearDesiredVpn();
            pending = true;
            errorResource = 0;
            message = host.getString(R.string.vpn_disconnected);
            changed.run();
            start(false, false);
            return;
        }
        requestConnect(false);
    }

    private void requestConnect(boolean autoResume) {
        if (closed || host.isFinishing() || endpoint == null || pending || connected) return;
        autoResumePending = autoResume;
        pending = true;
        errorResource = 0;
        message = host.getString(R.string.vpn_connecting);
        changed.run();
        int current = ++generation;
        CompletableFuture.supplyAsync(() -> VpnService.prepare(host.getApplicationContext()))
                .whenComplete((request, failure) -> host.runOnUiThread(() -> {
                    if (current != generation || host.isFinishing()) return;
                    if (failure != null) {
                        autoResumePending = false;
                        if (service != null) service.clearDesiredVpn();
                        fail(R.string.vpn_permission_check_failed);
                    } else if (request == null) {
                        autoResumePending = false;
                        start(true, autoResume);
                    } else {
                        try {
                            host.startActivityForResult(request, VPN_PERMISSION);
                        } catch (RuntimeException unavailable) {
                            autoResumePending = false;
                            if (service != null) service.clearDesiredVpn();
                            fail(R.string.vpn_permission_check_failed);
                        }
                    }
                }));
    }

    void onActivityResult(int request, int result) {
        if (pendingResult != null && request == installPermissionRequest) {
            // Settings does not reliably return RESULT_OK. Recheck the grant.
            finishInstallPermission();
            return;
        }
        if (request != VPN_PERMISSION || closed) return;
        boolean autoResume = autoResumePending;
        autoResumePending = false;
        if (result == Activity.RESULT_OK) {
            start(true, autoResume);
        } else {
            if (service != null) service.clearDesiredVpn();
            fail(R.string.vpn_permission_denied);
        }
    }

    private void start(boolean connect, boolean autoResume) {
        Intent intent = new Intent(host, AckwrapVpnService.class);
        try {
            if (connect) {
                host.startForegroundService(intent.setAction(
                        autoResume ? AckwrapVpnService.AUTO_CONNECT : AckwrapVpnService.CONNECT));
                requestNotificationPermissionIfNeeded();
            } else {
                host.startService(intent.setAction(AckwrapVpnService.DISCONNECT));
            }
        } catch (RuntimeException unavailable) {
            if (service != null) service.clearDesiredVpn();
            fail(R.string.vpn_service_disconnected);
        }
    }

    private void requestNotificationPermissionIfNeeded() {
        if (notificationPermissionRequested || Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return;
        if (host.isFinishing() || host.isDestroyed()) return;
        if (host.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
            return;
        }
        notificationPermissionRequested = true;
        try {
            host.requestPermissions(new String[]{Manifest.permission.POST_NOTIFICATIONS}, NOTIFICATION_PERMISSION);
        } catch (RuntimeException ignored) {
        }
    }

    private void fail(int resource) {
        Log.w("AckwrapVpn", "VPN request failed: " + host.getResources().getResourceEntryName(resource));
        pending = false;
        errorResource = resource;
        message = error();
        changed.run();
    }
}
