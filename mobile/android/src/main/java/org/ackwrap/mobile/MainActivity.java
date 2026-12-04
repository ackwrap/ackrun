package org.ackwrap.mobile;

import android.app.Activity;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.ServiceConnection;
import android.net.Uri;
import android.net.VpnService;
import android.os.Bundle;
import android.os.IBinder;
import android.webkit.CookieManager;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.io.ByteArrayInputStream;
import java.util.concurrent.CompletableFuture;

public final class MainActivity extends Activity {
    private static final int VPN_PERMISSION = 1;
    private AckwrapVpnService service;
    private boolean bound;
    private boolean active;
    private String endpoint;
    private String token;
    private volatile String managementAddress;
    private Button toggle;
    private Button management;
    private TextView status;
    private LinearLayout page;
    private WebView web;

    private final ServiceConnection connection = new ServiceConnection() {
        @Override public void onServiceConnected(ComponentName name, IBinder binder) {
            service = ((AckwrapVpnService.LocalBinder) binder).service();
            service.observe(MainActivity.this::update);
        }

        @Override public void onServiceDisconnected(ComponentName name) {
            service = null;
            update(null, null, false, "Local management disconnected");
        }
    };

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setOnApplyWindowInsetsListener((view, insets) -> {
            view.setPadding(insets.getSystemWindowInsetLeft(), insets.getSystemWindowInsetTop(),
                    insets.getSystemWindowInsetRight(), insets.getSystemWindowInsetBottom());
            return insets.consumeSystemWindowInsets();
        });
        status = new TextView(this);
        status.setText("Starting Ackwrap");
        toggle = new Button(this);
        toggle.setText("Connect VPN");
        toggle.setEnabled(false);
        toggle.setOnClickListener(view -> toggleVPN());
        management = new Button(this);
        management.setText("Open local management");
        management.setEnabled(false);
        management.setOnClickListener(view -> openManagement());
        page.addView(toggle);
        page.addView(status);
        page.addView(management);
        setContentView(page);
        bound = bindService(new Intent(this, AckwrapVpnService.class), connection, Context.BIND_AUTO_CREATE);
    }

    private void openManagement() {
        if (web == null) {
            web = new WebView(this);
            web.getSettings().setJavaScriptEnabled(true);
            web.getSettings().setDomStorageEnabled(true);
            web.getSettings().setAllowFileAccess(false);
            web.getSettings().setAllowContentAccess(false);
            web.setWebViewClient(new WebViewClient() {
                @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                    return !managementOrigin(request.getUrl());
                }

                @Override public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                    if (managementOrigin(request.getUrl())) return null;
                    return new WebResourceResponse("text/plain", "UTF-8", new ByteArrayInputStream(new byte[0]));
                }
            });
            page.addView(web, new LinearLayout.LayoutParams(-1, 0, 1));
            management.setVisibility(android.view.View.GONE);
        }
        loadManagement();
    }

    private void toggleVPN() {
        if (active) {
            toggle.setEnabled(false);
            startService(new Intent(this, AckwrapVpnService.class).setAction(AckwrapVpnService.DISCONNECT));
        } else {
            toggle.setEnabled(false);
            CompletableFuture.supplyAsync(() -> VpnService.prepare(getApplicationContext()))
                    .whenComplete((request, failure) -> runOnUiThread(() -> {
                        if (isDestroyed() || isFinishing()) return;
                        if (failure != null) {
                            status.setText("Could not check VPN permission");
                            toggle.setEnabled(true);
                        } else if (request == null) {
                            connectVPN();
                        } else {
                            startActivityForResult(request, VPN_PERMISSION);
                        }
                    }));
        }
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request != VPN_PERMISSION) return;
        if (result == RESULT_OK) connectVPN();
        else {
            status.setText("VPN permission was denied");
            toggle.setEnabled(true);
        }
    }

    private void connectVPN() {
        toggle.setEnabled(false);
        status.setText("Connecting VPN");
        startForegroundService(new Intent(this, AckwrapVpnService.class).setAction(AckwrapVpnService.CONNECT));
    }

    private void update(String endpoint, String token, boolean connected, String message) {
        active = connected;
        this.endpoint = endpoint;
        this.token = token;
        toggle.setText(connected ? "Disconnect VPN" : "Connect VPN");
        toggle.setEnabled(endpoint != null && !"Connecting VPN".equals(message));
        management.setEnabled(endpoint != null);
        status.setText(message);
        if (web != null) loadManagement();
    }

    private void loadManagement() {
        String address = endpoint;
        if (address == null || address.equals(managementAddress)) return;
        managementAddress = address;
        CookieManager.getInstance().setCookie(address + "/api/",
                "ackwrap_api_token=" + token + "; Path=/api; HttpOnly; SameSite=Strict", success -> {
                    if (success && !isDestroyed() && address.equals(managementAddress)) web.loadUrl(address);
                });
    }

    private boolean managementOrigin(Uri uri) {
        String endpoint = managementAddress;
        return endpoint != null && "http".equals(uri.getScheme()) && "127.0.0.1".equals(uri.getHost())
                && uri.getPort() == Uri.parse(endpoint).getPort();
    }

    @Override protected void onDestroy() {
        if (service != null) service.observe(null);
        if (bound) unbindService(connection);
        if (web != null) web.destroy();
        super.onDestroy();
    }
}
