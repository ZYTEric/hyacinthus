package io.github.rainstudent;

import android.app.Activity;
import android.app.AlertDialog;
import android.graphics.Color;
import android.view.Window;
import android.webkit.JavascriptInterface;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;

import org.json.JSONObject;

import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Tencent captcha used by the official app login. Gongxiaohu relies on the same
 * appId and returns a ticket/rand pair that /api/v3/user/login/app requires.
 */
final class CaptchaDialog {
    interface Listener {
        void onTicket(String ticket, String rand);
        void onCancel();
    }

    private CaptchaDialog() {}

    static void show(Activity activity, Listener listener) {
        WebView web = new WebView(activity);
        WebSettings settings = web.getSettings();
        settings.setJavaScriptEnabled(true);
        settings.setDomStorageEnabled(true);
        settings.setJavaScriptCanOpenWindowsAutomatically(true);
        settings.setUseWideViewPort(true);
        settings.setLoadWithOverviewMode(true);
        // The captcha runs inside a third-party iframe; without this its content stays blank.
        android.webkit.CookieManager.getInstance().setAcceptThirdPartyCookies(web, true);
        web.setBackgroundColor(Color.TRANSPARENT);
        web.setWebViewClient(new WebViewClient());

        AlertDialog dialog = new AlertDialog.Builder(activity)
                .setView(web)
                .setCancelable(true)
                .create();
        AtomicBoolean finished = new AtomicBoolean(false);

        web.addJavascriptInterface(new Object() {
            @JavascriptInterface
            public void onResult(String json) {
                activity.runOnUiThread(() -> {
                    if (finished.get()) return;
                    try {
                        JSONObject result = new JSONObject(json);
                        if (result.optInt("ret", -1) == 0) {
                            String ticket = result.optString("ticket", "");
                            String rand = result.optString("randstr", "");
                            if (!ticket.isBlank()) {
                                finished.set(true);
                                dialog.dismiss();
                                listener.onTicket(ticket, rand);
                                return;
                            }
                        }
                        finished.set(true);
                        dialog.dismiss();
                        listener.onCancel();
                    } catch (Exception error) {
                        finished.set(true);
                        dialog.dismiss();
                        listener.onCancel();
                    }
                });
            }

            @JavascriptInterface
            public void onError(String message) {
                activity.runOnUiThread(() -> {
                    if (finished.get()) return;
                    finished.set(true);
                    dialog.dismiss();
                    listener.onCancel();
                });
            }
        }, "AndroidCaptcha");

        dialog.setOnDismissListener(d -> {
            if (!finished.get()) {
                finished.set(true);
                listener.onCancel();
            }
            web.destroy();
        });
        dialog.show();
        Window window = dialog.getWindow();
        if (window != null) {
            // The captcha sizes itself from the viewport; a smaller window clips the challenge.
            window.setLayout(android.view.ViewGroup.LayoutParams.MATCH_PARENT,
                    android.view.ViewGroup.LayoutParams.MATCH_PARENT);
            window.setDimAmount(0.45f);
        }
        // Load after the dialog has settled so the captcha measures a stable viewport.
        web.postDelayed(() -> web.loadDataWithBaseURL(
                "https://www.yuketang.cn/", html(), "text/html", "UTF-8", null), 400);
    }

    private static String html() {
        return "<!DOCTYPE html><html><head><meta charset=\"utf-8\">"
                + "<meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
                + "<style>html,body{margin:0;padding:0;background:#ffffff;height:100%}"
                + "#bar{position:fixed;left:0;right:0;bottom:0;padding:10px;"
                + "font:14px sans-serif;color:#333;background:#f2f2f2;z-index:1}"
                + "#bar button{font-size:14px;padding:8px 14px;margin-left:8px}</style>"
                + "<script src=\"https://ssl.captcha.qq.com/TCaptcha.js\"></script>"
                + "</head><body>"
                + "<div id=\"bar\"><span id=\"msg\">正在加载安全验证…</span>"
                + "<button onclick=\"startCaptcha()\">重新验证</button></div>"
                + "<script>"
                + "function startCaptcha(){"
                + "  var msg=document.getElementById('msg');"
                + "  try{"
                + "    if(typeof TencentCaptcha==='undefined'){"
                + "      msg.textContent='安全验证脚本未加载，请检查网络后点「重新验证」';return;}"
                + "    msg.textContent='请完成安全验证';"
                + "    var cap=new TencentCaptcha('2091064951',function(res){"
                + "      AndroidCaptcha.onResult(JSON.stringify(res));"
                + "    },{});"
                + "    cap.show();"
                + "  }catch(e){msg.textContent='验证组件异常：'+e;}"
                + "}"
                + "setTimeout(startCaptcha,300);"
                + "</script></body></html>";
    }
}
