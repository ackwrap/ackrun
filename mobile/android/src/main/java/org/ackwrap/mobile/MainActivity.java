package org.ackwrap.mobile;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.Intent;
import android.content.SharedPreferences;
import android.graphics.Color;
import android.graphics.Insets;
import android.graphics.Typeface;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Log;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.Window;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.webkit.CookieManager;
import android.webkit.JavascriptInterface;
import android.webkit.JsResult;
import android.webkit.ValueCallback;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.TextView;
import android.widget.Toast;
import android.window.OnBackInvokedCallback;
import android.window.OnBackInvokedDispatcher;

import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayInputStream;
import java.util.ArrayList;
import java.util.Locale;
import java.util.Set;
import java.util.concurrent.atomic.AtomicBoolean;

public final class MainActivity extends Activity {
    private static final String TAG = "AckwrapShell";
    private static final String PREFS = "ackwrap_shell";
    private static final String KEY_THEME = "theme";
    private static final int FILE_CHOOSER_REQUEST = 0x4159;
    private static final int DARK_BG = 0xFF101113;
    private static final int LIGHT_BG = 0xFFF7F1E4;
    private static final int DARK_TEXT = 0xFFF4EFE6;
    private static final int DARK_MUTED = 0xFFA39B91;
    private static final int LIGHT_TEXT = 0xFF2B2118;
    private static final int LIGHT_MUTED = 0xFF6F6152;
    private static final int ACCENT_COLOR = 0xFFE8933A;
    private static final long SPLASH_WATCHDOG_MS = 12000L;
    private static final Set<String> PROBE_HOSTS = Set.of(
            "api.ipify.org",
            "api6.ipify.org",
            "api.ip.sb",
            "ident.me",
            "www.baidu.com",
            "chatgpt.com",
            "github.com",
            "www.youtube.com"
    );

    private final Handler mainHandler = new Handler(Looper.getMainLooper());
    private final VpnClient vpn = new VpnClient(this, this::update);
    private volatile String managementAddress;
    private boolean pageReady;
    private boolean visualCallbackPending;
    private boolean lightTheme;
    private long lastBackPressMs;
    private Runnable splashWatchdog;
    private Runnable pageFinishedFallback;
    private Runnable splashGoneFallback;

    private FrameLayout root;
    private WebView web;
    private LinearLayout splashOverlay;
    private TextView splashTitle;
    private TextView splashStatus;
    private ProgressBar splashProgress;
    private Button retryButton;
    private OnBackInvokedCallback backCallback;
    private ValueCallback<Uri[]> fileChooserCallback;

    private final class MobileBridge {
        @JavascriptInterface public String getVpnState() {
            return buildVpnStateJson();
        }

        @JavascriptInterface public void toggleVpn() {
            runOnUiThread(() -> vpn.setConnected(!vpn.connected));
        }

        @JavascriptInterface public void connectVpn() {
            runOnUiThread(() -> vpn.setConnected(true));
        }

        @JavascriptInterface public void disconnectVpn() {
            runOnUiThread(() -> vpn.setConnected(false));
        }

        @JavascriptInterface public void setTheme(String theme) {
            final boolean isLight = "light".equals(theme);
            runOnUiThread(() -> {
                if (!isDestroyed() && !isFinishing()) {
                    applyShellTheme(isLight, true);
                }
            });
        }

        @JavascriptInterface public void notifyAppReady() {
            runOnUiThread(() -> {
                if (!isDestroyed() && !isFinishing()) {
                    markPageReady();
                }
            });
        }
    }

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        SharedPreferences prefs = getSharedPreferences(PREFS, MODE_PRIVATE);
        lightTheme = "light".equals(prefs.getString(KEY_THEME, "dark"));

        configureEdgeToEdge();
        buildLayout();
        applyShellTheme(lightTheme, false);
        registerBackHandler();
        scheduleSplashWatchdog();

        vpn.bind();
    }

    private void configureEdgeToEdge() {
        Window window = getWindow();
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false);
        } else {
            //noinspection deprecation
            window.getDecorView().setSystemUiVisibility(
                    View.SYSTEM_UI_FLAG_LAYOUT_STABLE | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
        }
    }

    private void buildLayout() {
        root = new FrameLayout(this);
        root.setLayoutParams(new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT));

        root.setOnApplyWindowInsetsListener((view, insets) -> {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                Insets bars = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.ime());
                view.setPadding(bars.left, bars.top, bars.right, bars.bottom);
                return WindowInsets.CONSUMED;
            }
            //noinspection deprecation
            view.setPadding(
                    insets.getSystemWindowInsetLeft(),
                    insets.getSystemWindowInsetTop(),
                    insets.getSystemWindowInsetRight(),
                    insets.getSystemWindowInsetBottom());
            //noinspection deprecation
            return insets.consumeSystemWindowInsets();
        });

        web = new WebView(this);
        web.setOverScrollMode(View.OVER_SCROLL_NEVER);
        WebSettings settings = web.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setAllowFileAccess(false);
        settings.setAllowContentAccess(true);
        settings.setBuiltInZoomControls(false);
        settings.setDisplayZoomControls(false);
        settings.setSupportZoom(false);
        web.addJavascriptInterface(new MobileBridge(), "AckwrapMobile");
        web.setWebChromeClient(new WebChromeClient() {
            @Override public boolean onJsAlert(WebView view, String url, String message, JsResult result) {
                return showJsDialog(message, result, false);
            }

            @Override public boolean onJsConfirm(WebView view, String url, String message, JsResult result) {
                return showJsDialog(message, result, true);
            }

            @Override public boolean onShowFileChooser(
                    WebView webView,
                    ValueCallback<Uri[]> filePathCallback,
                    FileChooserParams fileChooserParams) {
                cancelPendingFileChooser();
                boolean allowMultiple = fileChooserParams != null
                        && fileChooserParams.getMode() == FileChooserParams.MODE_OPEN_MULTIPLE;
                Intent openDocument = buildFileChooserIntent(Intent.ACTION_OPEN_DOCUMENT, fileChooserParams, allowMultiple);
                fileChooserCallback = filePathCallback;
                try {
                    startActivityForResult(openDocument, FILE_CHOOSER_REQUEST);
                    return true;
                } catch (ActivityNotFoundException fallback) {
                    try {
                        Intent getContent = buildFileChooserIntent(Intent.ACTION_GET_CONTENT, fileChooserParams, allowMultiple);
                        CharSequence title = fileChooserParams != null ? fileChooserParams.getTitle() : null;
                        startActivityForResult(Intent.createChooser(getContent, title), FILE_CHOOSER_REQUEST);
                        return true;
                    } catch (RuntimeException e) {
                        Log.w(TAG, "No file chooser activity available", e);
                    }
                } catch (RuntimeException e) {
                    Log.w(TAG, "Could not launch file chooser", e);
                }
                fileChooserCallback = null;
                filePathCallback.onReceiveValue(null);
                return true;
            }
        });
        web.setWebViewClient(new WebViewClient() {
            @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                return !managementOrigin(request.getUrl());
            }

            @Override public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                Uri uri = request.getUrl();
                if (managementOrigin(uri)) return null;
                if (!request.isForMainFrame() && isAllowedProbeRequest(request)) return null;
                return new WebResourceResponse("text/plain", "UTF-8", new ByteArrayInputStream(new byte[0]));
            }

            @Override public void onPageFinished(WebView view, String url) {
                if (url == null || !managementOrigin(Uri.parse(url))) return;
                pushVpnStateToWeb();
                if (!pageReady) {
                    cancelPageFinishedFallback();
                    pageFinishedFallback = () -> {
                        if (!isDestroyed() && !isFinishing() && !pageReady) {
                            markPageReady();
                        }
                    };
                    mainHandler.postDelayed(pageFinishedFallback, 250L);
                }
            }

            @Override public void onReceivedError(WebView view, WebResourceRequest request, WebResourceError error) {
                if (!request.isForMainFrame()) return;
                CharSequence desc = error == null ? null : error.getDescription();
                showSplashError(desc != null && desc.length() > 0 ? desc.toString() : getString(R.string.vpn_service_disconnected));
            }
        });
        root.addView(web, new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT));

        buildSplashOverlay();
        root.addView(splashOverlay, new FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT));

        setContentView(root);
    }

    private void buildSplashOverlay() {
        splashOverlay = new LinearLayout(this);
        splashOverlay.setOrientation(LinearLayout.VERTICAL);
        splashOverlay.setGravity(Gravity.CENTER);
        int pad = dp(32);
        splashOverlay.setPadding(pad, pad, pad, pad);
        splashOverlay.setClickable(true);
        splashOverlay.setFocusable(true);

        ImageView logo = new ImageView(this);
        logo.setImageResource(R.drawable.ic_brand_mark);
        logo.setContentDescription(getString(R.string.app_name));
        LinearLayout.LayoutParams logoParams = new LinearLayout.LayoutParams(dp(84), dp(84));
        logoParams.bottomMargin = dp(18);
        splashOverlay.addView(logo, logoParams);

        splashTitle = new TextView(this);
        splashTitle.setText(R.string.app_name);
        splashTitle.setTextSize(TypedValue.COMPLEX_UNIT_SP, 22);
        splashTitle.setTypeface(Typeface.DEFAULT_BOLD);
        splashTitle.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams titleParams = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT);
        titleParams.bottomMargin = dp(8);
        splashOverlay.addView(splashTitle, titleParams);

        splashStatus = new TextView(this);
        splashStatus.setText(R.string.splash_starting);
        splashStatus.setTextSize(TypedValue.COMPLEX_UNIT_SP, 13);
        splashStatus.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams statusParams = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT);
        statusParams.bottomMargin = dp(20);
        splashOverlay.addView(splashStatus, statusParams);

        splashProgress = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        splashProgress.setIndeterminate(true);
        splashProgress.getIndeterminateDrawable().setTint(ACCENT_COLOR);
        LinearLayout.LayoutParams progressParams = new LinearLayout.LayoutParams(dp(160), dp(4));
        progressParams.bottomMargin = dp(18);
        splashOverlay.addView(splashProgress, progressParams);

        retryButton = new Button(this);
        retryButton.setText(R.string.splash_retry);
        retryButton.setAllCaps(false);
        retryButton.setTextColor(Color.WHITE);
        retryButton.setTextSize(TypedValue.COMPLEX_UNIT_SP, 14);
        retryButton.setPadding(dp(28), dp(10), dp(28), dp(10));
        GradientDrawable btnBg = new GradientDrawable();
        btnBg.setColor(ACCENT_COLOR);
        btnBg.setCornerRadius(dp(999));
        retryButton.setBackground(btnBg);
        retryButton.setVisibility(View.GONE);
        retryButton.setOnClickListener(view -> retryStartup());
        splashOverlay.addView(retryButton, new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT));
    }

    private void retryStartup() {
        cancelSplashWatchdog();
        cancelPageFinishedFallback();
        cancelSplashGoneFallback();
        pageReady = false;
        visualCallbackPending = false;
        splashOverlay.animate().cancel();
        splashOverlay.setAlpha(1f);
        splashOverlay.setVisibility(View.VISIBLE);
        splashProgress.setVisibility(View.VISIBLE);
        retryButton.setVisibility(View.GONE);
        splashStatus.setText(R.string.splash_starting);
        managementAddress = null;
        scheduleSplashWatchdog();
        if (vpn.endpoint != null) {
            loadManagement();
        } else {
            vpn.retry();
        }
    }

    private void showSplashError(String message) {
        cancelSplashWatchdog();
        cancelPageFinishedFallback();
        cancelSplashGoneFallback();
        pageReady = false;
        visualCallbackPending = false;
        splashOverlay.animate().cancel();
        splashOverlay.setAlpha(1f);
        splashOverlay.setVisibility(View.VISIBLE);
        splashProgress.setVisibility(View.GONE);
        retryButton.setVisibility(View.VISIBLE);
        splashStatus.setText(message);
    }

    private void markPageReady() {
        cancelSplashWatchdog();
        cancelPageFinishedFallback();
        pageReady = true;
        pushVpnStateToWeb();
        if (splashOverlay == null || splashOverlay.getVisibility() != View.VISIBLE) return;
        if (web == null) {
            hideSplash();
            return;
        }
        if (visualCallbackPending) return;
        visualCallbackPending = true;
        web.postVisualStateCallback(1L, new WebView.VisualStateCallback() {
            @Override public void onComplete(long requestId) {
                visualCallbackPending = false;
                if (!isDestroyed() && !isFinishing()) {
                    hideSplash();
                }
            }
        });
        cancelSplashGoneFallback();
        splashGoneFallback = () -> {
            visualCallbackPending = false;
            if (!isDestroyed() && !isFinishing()) {
                hideSplash();
            }
        };
        mainHandler.postDelayed(splashGoneFallback, 1500L);
    }

    private void hideSplash() {
        if (splashOverlay == null || splashOverlay.getVisibility() != View.VISIBLE) return;
        cancelSplashGoneFallback();
        if (splashProgress != null) splashProgress.setVisibility(View.GONE);
        splashOverlay.animate().cancel();
        splashOverlay.setAlpha(1f);
        splashOverlay.setVisibility(View.GONE);
    }

    private void scheduleSplashWatchdog() {
        cancelSplashWatchdog();
        splashWatchdog = () -> {
            if (isDestroyed() || isFinishing() || pageReady) return;
            if (splashOverlay == null || splashOverlay.getVisibility() != View.VISIBLE) return;
            if (retryButton != null && retryButton.getVisibility() == View.VISIBLE) return;
            String currentUrl = web == null ? null : web.getUrl();
            if (currentUrl != null && managementOrigin(Uri.parse(currentUrl))) {
                markPageReady();
                return;
            }
            showSplashError(getString(R.string.vpn_service_disconnected));
        };
        mainHandler.postDelayed(splashWatchdog, SPLASH_WATCHDOG_MS);
    }

    private void cancelSplashWatchdog() {
        if (splashWatchdog != null) {
            mainHandler.removeCallbacks(splashWatchdog);
            splashWatchdog = null;
        }
    }

    private void cancelPageFinishedFallback() {
        if (pageFinishedFallback != null) {
            mainHandler.removeCallbacks(pageFinishedFallback);
            pageFinishedFallback = null;
        }
    }

    private void cancelSplashGoneFallback() {
        if (splashGoneFallback != null) {
            mainHandler.removeCallbacks(splashGoneFallback);
            splashGoneFallback = null;
        }
    }

    @Override protected void onResume() {
        super.onResume();
        if (pageReady) {
            hideSplash();
        } else if (vpn.endpoint != null && managementAddress == null) {
            loadManagement();
        }
    }

    @Override public void onWindowFocusChanged(boolean hasFocus) {
        super.onWindowFocusChanged(hasFocus);
        if (hasFocus) {
            applyShellTheme(lightTheme, false);
        }
    }

    private void applyShellTheme(boolean isLight, boolean persist) {
        lightTheme = isLight;
        if (persist) {
            getSharedPreferences(PREFS, MODE_PRIVATE)
                    .edit()
                    .putString(KEY_THEME, isLight ? "light" : "dark")
                    .apply();
        }
        int bg = isLight ? LIGHT_BG : DARK_BG;
        int fg = isLight ? LIGHT_TEXT : DARK_TEXT;
        int muted = isLight ? LIGHT_MUTED : DARK_MUTED;

        Window window = getWindow();
        window.setBackgroundDrawable(new ColorDrawable(bg));
        if (root != null) root.setBackgroundColor(bg);
        if (web != null) web.setBackgroundColor(bg);
        if (splashOverlay != null) splashOverlay.setBackgroundColor(bg);
        if (splashTitle != null) splashTitle.setTextColor(fg);
        if (splashStatus != null) splashStatus.setTextColor(muted);

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            WindowInsetsController controller = window.getInsetsController();
            if (controller != null) {
                int mask = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
                        | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
                controller.setSystemBarsAppearance(isLight ? mask : 0, mask);
            }
        } else {
            //noinspection deprecation
            window.setStatusBarColor(bg);
            //noinspection deprecation
            window.setNavigationBarColor(bg);
            //noinspection deprecation
            int flags = window.getDecorView().getSystemUiVisibility();
            //noinspection deprecation
            int lightFlags = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR;
            flags = isLight ? (flags | lightFlags) : (flags & ~lightFlags);
            //noinspection deprecation
            window.getDecorView().setSystemUiVisibility(flags);
        }
    }

    private void registerBackHandler() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            backCallback = this::handleBackNavigation;
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                    OnBackInvokedDispatcher.PRIORITY_DEFAULT, backCallback);
        }
    }

    @Override
    @SuppressWarnings("deprecation")
    public void onBackPressed() {
        handleBackNavigation();
    }

    private void handleBackNavigation() {
        if (web == null || !pageReady) {
            moveTaskToBack(true);
            return;
        }
        web.evaluateJavascript(
                "(function(){try{return typeof window.__ackwrapHandleBack==='function'&&Boolean(window.__ackwrapHandleBack());}catch(e){return false;}})()",
                result -> {
                    if ("true".equals(result)) return;
                    if (web != null && web.canGoBack()) {
                        web.goBack();
                        return;
                    }
                    long now = SystemClock.elapsedRealtime();
                    if (now - lastBackPressMs < 2000) {
                        moveTaskToBack(true);
                    } else {
                        lastBackPressMs = now;
                        Toast.makeText(this, R.string.back_press_again, Toast.LENGTH_SHORT).show();
                    }
                });
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request == FILE_CHOOSER_REQUEST) {
            ValueCallback<Uri[]> callback = fileChooserCallback;
            fileChooserCallback = null;
            if (callback != null) {
                callback.onReceiveValue(extractChosenUris(result, data));
            }
            return;
        }
        vpn.onActivityResult(request, result);
    }

    private boolean showJsDialog(String message, JsResult result, boolean confirm) {
        if (isFinishing() || isDestroyed()) {
            result.cancel();
            return true;
        }
        AtomicBoolean resolved = new AtomicBoolean(false);
        try {
            AlertDialog.Builder builder = new AlertDialog.Builder(this)
                    .setTitle(R.string.app_name)
                    .setMessage(message == null ? "" : message)
                    .setPositiveButton(android.R.string.ok, (dialog, which) -> {
                        if (resolved.compareAndSet(false, true)) result.confirm();
                    })
                    .setOnCancelListener(dialog -> {
                        if (resolved.compareAndSet(false, true)) result.cancel();
                    })
                    .setOnDismissListener(dialog -> {
                        if (resolved.compareAndSet(false, true)) result.cancel();
                    });
            if (confirm) {
                builder.setNegativeButton(android.R.string.cancel, (dialog, which) -> {
                    if (resolved.compareAndSet(false, true)) result.cancel();
                });
            }
            builder.show();
        } catch (RuntimeException e) {
            Log.w(TAG, "Could not display JavaScript dialog", e);
            if (resolved.compareAndSet(false, true)) result.cancel();
        }
        return true;
    }

    private static Intent buildFileChooserIntent(
            String action,
            WebChromeClient.FileChooserParams params,
            boolean allowMultiple) {
        Intent intent = new Intent(action)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
        ArrayList<String> mimeTypes = new ArrayList<>();
        boolean sawNonMimeFilter = false;
        if (params != null && params.getAcceptTypes() != null) {
            for (String raw : params.getAcceptTypes()) {
                if (raw == null) continue;
                for (String token : raw.split(",")) {
                    String trimmed = token.trim();
                    if (trimmed.isEmpty()) continue;
                    if (trimmed.contains("/")) {
                        mimeTypes.add(trimmed);
                    } else {
                        sawNonMimeFilter = true;
                    }
                }
            }
        }
        if (sawNonMimeFilter || mimeTypes.isEmpty()) {
            intent.setType("*/*");
        } else if (mimeTypes.size() == 1) {
            intent.setType(mimeTypes.get(0));
        } else {
            intent.setType("*/*");
            intent.putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes.toArray(new String[0]));
        }
        if (allowMultiple) {
            intent.putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
        }
        return intent;
    }

    private static Uri[] extractChosenUris(int result, Intent data) {
        if (result != RESULT_OK || data == null) return null;
        ClipData clip = data.getClipData();
        if (clip != null && clip.getItemCount() > 0) {
            ArrayList<Uri> uris = new ArrayList<>(clip.getItemCount());
            for (int i = 0; i < clip.getItemCount(); i++) {
                Uri uri = clip.getItemAt(i).getUri();
                if (uri != null) uris.add(uri);
            }
            if (!uris.isEmpty()) return uris.toArray(new Uri[0]);
        }
        if (data.getData() != null) {
            return new Uri[]{data.getData()};
        }
        return WebChromeClient.FileChooserParams.parseResult(result, data);
    }

    private void cancelPendingFileChooser() {
        if (fileChooserCallback != null) {
            fileChooserCallback.onReceiveValue(null);
            fileChooserCallback = null;
        }
    }

    private void update() {
        if (vpn.endpoint != null) {
            if (!pageReady && splashStatus != null) {
                splashStatus.setText(R.string.splash_loading);
            }
            loadManagement();
        } else if (!vpn.error().isEmpty()) {
            showSplashError(vpn.error());
        }

        pushVpnStateToWeb();
    }

    private void loadManagement() {
        String address = vpn.endpoint;
        if (address == null || address.equals(managementAddress)) return;
        managementAddress = address;
        scheduleSplashWatchdog();
        CookieManager cookies = CookieManager.getInstance();
        cookies.setAcceptCookie(true);
        cookies.setCookie(address + "/api/",
                "ackwrap_api_token=" + vpn.token + "; Path=/api; HttpOnly; SameSite=Strict", ignored -> {
                    cookies.flush();
                    if (!isDestroyed() && !isFinishing() && address.equals(managementAddress) && web != null) {
                        web.loadUrl(address);
                    }
                });
    }

    private String buildVpnStateJson() {
        JSONObject payload = new JSONObject();
        try {
            payload.put("connected", vpn.connected);
            payload.put("connecting", vpn.pending);
            payload.put("ready", vpn.endpoint != null);
            payload.put("message", vpn.message);
            payload.put("error", vpn.error());
            payload.put("errorEn", vpn.errorFor("en"));
            payload.put("errorZh", vpn.errorFor("zh"));
        } catch (JSONException ignored) {
        }
        return payload.toString();
    }

    private void pushVpnStateToWeb() {
        if (web == null || !pageReady) return;
        String payload = buildVpnStateJson();
        web.evaluateJavascript(
                "window.dispatchEvent(new CustomEvent('ackwrap-mobile-vpn',{detail:" + payload + "}));",
                null);
    }

    private boolean isAllowedProbeRequest(WebResourceRequest request) {
        if (!"GET".equalsIgnoreCase(request.getMethod())) return false;
        Uri uri = request.getUrl();
        if (uri == null || !"https".equalsIgnoreCase(uri.getScheme())) return false;
        String host = uri.getHost();
        return host != null && PROBE_HOSTS.contains(host.toLowerCase(Locale.ROOT));
    }

    private boolean managementOrigin(Uri uri) {
        String current = managementAddress;
        return current != null && "http".equals(uri.getScheme()) && "127.0.0.1".equals(uri.getHost())
                && uri.getPort() == Uri.parse(current).getPort();
    }

    private int dp(int value) {
        return Math.round(TypedValue.applyDimension(
                TypedValue.COMPLEX_UNIT_DIP, value, getResources().getDisplayMetrics()));
    }

    @Override protected void onDestroy() {
        cancelSplashWatchdog();
        cancelPageFinishedFallback();
        cancelSplashGoneFallback();
        cancelPendingFileChooser();
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU && backCallback != null) {
            getOnBackInvokedDispatcher().unregisterOnBackInvokedCallback(backCallback);
        }
        vpn.close();
        if (web != null) {
            web.removeJavascriptInterface("AckwrapMobile");
            web.destroy();
        }
        super.onDestroy();
    }
}
