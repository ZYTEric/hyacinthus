package io.github.rainstudent;

import android.app.Activity;
import android.app.Dialog;
import android.graphics.Color;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.util.Log;
import android.view.Gravity;
import android.view.ViewGroup;
import android.view.Window;
import android.view.WindowManager;
import android.webkit.ConsoleMessage;
import android.webkit.CookieManager;
import android.webkit.JavascriptInterface;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceError;
import android.webkit.WebResourceRequest;
import android.webkit.WebResourceResponse;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

import org.json.JSONObject;

import java.io.IOException;
import java.io.InputStream;

/**
 * 腾讯防水墙：全屏透明 WebView 挂载 TCaptcha，看起来和官方客户端一致。
 * 页面走 https://appassets.local/，file:// 来源下 SDK 会渲染失败。
 */
final class CaptchaDialog {
    private static final String HOST = "appassets.local";

    interface Callback {
        void onResult(String ticket, String randstr);

        void onCancel();
    }

    private CaptchaDialog() {}

    static void show(Activity activity, Callback callback) {
        Dialog dialog = new Dialog(activity);
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE);

        FrameLayout root = new FrameLayout(activity);
        WebView web = new WebView(activity);
        WebSettings settings = web.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setJavaScriptCanOpenWindowsAutomatically(true);
        settings.setMediaPlaybackRequiresUserGesture(false);
        WebView.setWebContentsDebuggingEnabled(true);
        web.setBackgroundColor(Color.TRANSPARENT);
        CookieManager cookies = CookieManager.getInstance();
        cookies.setAcceptCookie(true);
        cookies.setAcceptThirdPartyCookies(web, true);
        root.addView(web, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        Bridge bridge = new Bridge(activity, dialog, callback);
        web.addJavascriptInterface(bridge, "TCap");
        web.setWebViewClient(new WebViewClient() {
            @Override public WebResourceResponse shouldInterceptRequest(WebView view,
                                                                        WebResourceRequest request) {
                Uri url = request.getUrl();
                if (!HOST.equals(url.getHost())) return null;
                String path = url.getPath();
                if (path == null || path.equals("/")) path = "/captcha.html";
                try {
                    // 不能在这里关闭流：WebView 异步读取，提前 close 会原生崩溃。
                    InputStream stream = activity.getAssets().open(path.substring(1));
                    return new WebResourceResponse("text/html", "utf-8", stream);
                } catch (IOException e) {
                    Log.d("Captcha", "asset missing: " + path);
                    return null;
                }
            }

            @Override public void onReceivedError(WebView view, WebResourceRequest request,
                                                  WebResourceError error) {
                if (request != null && request.isForMainFrame()) {
                    Log.d("Captcha", "main frame error: " + error.getDescription());
                    bridge.cancel("安全验证加载失败");
                }
            }

            @Override public void onPageFinished(WebView view, String url) {
                Log.d("Captcha", "page finished: " + url);
            }
        });
        web.setWebChromeClient(new WebChromeClient() {
            @Override public boolean onConsoleMessage(ConsoleMessage message) {
                Log.d("Captcha", message.message() + " @" + message.lineNumber());
                return true;
            }
        });

        root.addView(buildActions(activity, dialog, web, bridge),
                overlayParams(activity));

        dialog.setContentView(root);
        dialog.setCanceledOnTouchOutside(false);
        dialog.setOnCancelListener(ignored -> callback.onCancel());
        dialog.setOnDismissListener(ignored -> web.destroy());
        dialog.show();

        Window window = dialog.getWindow();
        if (window != null) {
            window.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
            window.addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND);
            window.setDimAmount(0f);
            window.setLayout(ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT);
        }
        web.loadUrl("https://" + HOST + "/captcha.html?appId=2091064951");
    }

    /** 顶部右侧的小胶囊，只作为逃生入口；正常时用验证码自带的关闭按钮。 */
    private static LinearLayout buildActions(Activity activity, Dialog dialog, WebView web,
                                             Bridge bridge) {
        Ui ui = Ui.of(activity);
        LinearLayout row = new LinearLayout(activity);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        GradientDrawable background = new GradientDrawable();
        background.setColor(0xcc1f1f1f);
        background.setCornerRadius(Ui.dp(activity, 18));
        row.setBackground(background);
        row.setPadding(Ui.dp(activity, 6), Ui.dp(activity, 2),
                Ui.dp(activity, 6), Ui.dp(activity, 2));

        TextView reload = ui.text(activity, "重新加载", () -> {});
        reload.setTextColor(Color.WHITE);
        reload.setTextSize(12);
        reload.setOnClickListener(view -> {
            Log.d("Captcha", "reload requested");
            web.reload();
        });
        TextView cancel = ui.text(activity, "取消", () -> {});
        cancel.setTextColor(Color.WHITE);
        cancel.setTextSize(12);
        cancel.setOnClickListener(view -> {
            dialog.dismiss();
            bridge.callbackCancel();
        });
        row.addView(reload);
        row.addView(cancel);
        return row;
    }

    private static FrameLayout.LayoutParams overlayParams(Activity activity) {
        FrameLayout.LayoutParams params = new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT,
                Gravity.TOP | Gravity.END);
        params.topMargin = Ui.dp(activity, 28);
        params.rightMargin = Ui.dp(activity, 16);
        return params;
    }

    private static final class Bridge {
        private final Activity activity;
        private final Dialog dialog;
        private final Callback callback;
        private boolean done;

        Bridge(Activity activity, Dialog dialog, Callback callback) {
            this.activity = activity;
            this.dialog = dialog;
            this.callback = callback;
        }

        @JavascriptInterface
        public void post(String json) {
            if (done) return;
            try {
                JSONObject result = new JSONObject(json);
                String ticket = result.optString("ticket", "");
                String rand = result.optString("randstr", "");
                if (!ticket.trim().isEmpty()) {
                    done = true;
                    activity.runOnUiThread(() -> {
                        if (dialog.isShowing()) dialog.dismiss();
                        callback.onResult(ticket, rand);
                    });
                } else {
                    cancel("已取消安全验证");
                }
            } catch (Exception ignored) {
                cancel("安全验证返回格式异常");
            }
        }

        void callbackCancel() {
            cancel("已取消安全验证");
        }

        void cancel(String message) {
            if (done) return;
            done = true;
            activity.runOnUiThread(() -> {
                if (dialog.isShowing()) dialog.dismiss();
                callback.onCancel();
            });
        }
    }
}
