package io.github.rainstudent;

import android.app.Activity;
import android.os.Handler;

import java.io.IOException;
import java.util.function.Consumer;

/** 手机号登录共用的「先试一次、遇到 50046 再弹防水墙」逻辑。 */
final class LoginSupport {
    interface Action {
        void run(String ticket, String randstr) throws IOException;
    }

    private LoginSupport() {}

    /**
     * ticket/randstr 在同一窗口内可复用；只有服务端明确回 50046 才让用户重新验证，
     * 避免每点一步都滑一次。
     */
    static void withCaptcha(Activity activity, Handler main, String[] ticket, String[] randstr,
                            Action action, Runnable onSuccess, Consumer<String> onError) {
        new Thread(() -> {
            try {
                action.run(ticket[0], randstr[0]);
                main.post(onSuccess);
            } catch (YktLogin.NeedCaptchaException e) {
                main.post(() -> CaptchaDialog.show(activity, new CaptchaDialog.Callback() {
                    @Override public void onResult(String value, String rand) {
                        ticket[0] = value;
                        randstr[0] = rand;
                        withCaptcha(activity, main, ticket, randstr, action, onSuccess, onError);
                    }

                    @Override public void onCancel() {
                        onError.accept("已取消安全验证");
                    }
                }));
            } catch (IOException e) {
                String text = e.getMessage();
                main.post(() -> onError.accept(
                        text == null || text.trim().isEmpty() ? "网络异常，请重试" : text));
            }
        }, "ykt-login").start();
    }
}
