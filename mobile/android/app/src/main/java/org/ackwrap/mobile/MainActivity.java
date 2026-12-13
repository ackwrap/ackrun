package org.ackwrap.mobile;

import android.content.Intent;
import android.graphics.Color;
import android.os.Build;
import android.os.Bundle;
import android.view.Window;

import java.util.HashMap;
import java.util.Map;

import io.flutter.embedding.android.FlutterActivity;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.plugin.common.MethodChannel;

public final class MainActivity extends FlutterActivity {
    private final VpnClient vpn = new VpnClient(this, this::publish);
    private MethodChannel channel;

    @Override
    @SuppressWarnings("deprecation")
    protected void onCreate(Bundle state) {
        super.onCreate(state);
        Window window = getWindow();
        window.setStatusBarColor(Color.TRANSPARENT);
        window.setNavigationBarColor(Color.TRANSPARENT);
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.setNavigationBarContrastEnforced(false);
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false);
        }
        vpn.bind();
    }

    @Override public void configureFlutterEngine(FlutterEngine engine) {
        super.configureFlutterEngine(engine);
        channel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), "org.ackwrap.mobile/vpn");
        channel.setMethodCallHandler((call, result) -> {
            switch (call.method) {
                case "state": break;
                case "connect": vpn.setConnected(true); break;
                case "disconnect": vpn.setConnected(false); break;
                case "retry": vpn.retry(); break;
                default: result.notImplemented(); return;
            }
            result.success(snapshot());
        });
    }

    private Map<String, Object> snapshot() {
        Map<String, Object> value = new HashMap<>();
        value.put("connected", vpn.connected);
        value.put("pending", vpn.pending);
        value.put("error", vpn.error());
        value.put("errorEn", vpn.errorFor("en"));
        value.put("errorZh", vpn.errorFor("zh"));
        value.put("endpoint", vpn.endpoint);
        value.put("token", vpn.token);
        value.put("filesDir", getFilesDir().getAbsolutePath());
        return value;
    }

    private void publish() {
        if (channel != null) channel.invokeMethod("changed", snapshot());
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        vpn.onActivityResult(request, result);
    }

    @Override public void cleanUpFlutterEngine(FlutterEngine engine) {
        channel.setMethodCallHandler(null);
        channel = null;
        super.cleanUpFlutterEngine(engine);
    }

    @Override protected void onDestroy() {
        vpn.close();
        super.onDestroy();
    }
}
