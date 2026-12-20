package io.github.rainstudent;

import android.app.Activity;
import android.app.AlertDialog;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.view.Gravity;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;

/** 短信验证码登录：手机号 + 验证码。 */
final class SmsLoginDialog {
    interface Callback {
        void onSuccess(YktLogin.Session session);
    }

    private SmsLoginDialog() {}

    static void show(Activity activity, String site, Callback callback) {
        Ui ui = Ui.of(activity);
        Handler main = new Handler(Looper.getMainLooper());
        String[] ticket = {""};
        String[] randstr = {""};
        final int[] countdown = {0};

        EditText phone = new EditText(activity);
        phone.setHint("手机号");
        phone.setInputType(InputType.TYPE_CLASS_PHONE);
        phone.setSingleLine(true);
        phone.setTextSize(16);

        EditText code = new EditText(activity);
        code.setHint("短信验证码");
        code.setInputType(InputType.TYPE_CLASS_NUMBER);
        code.setSingleLine(true);
        code.setTextSize(16);

        TextView status = ui.body(activity, "", ui.onSurfaceVariant, 12);
        status.setPadding(0, Ui.dp(activity, 8), 0, 0);

        Button send = ui.text(activity, "获取验证码", () -> {});

        LinearLayout layout = new LinearLayout(activity);
        layout.setOrientation(LinearLayout.VERTICAL);
        layout.setPadding(Ui.dp(activity, 20), Ui.dp(activity, 8), Ui.dp(activity, 20), 0);
        layout.addView(phone);
        layout.addView(code);
        LinearLayout sendRow = new LinearLayout(activity);
        sendRow.setGravity(Gravity.END);
        sendRow.addView(send);
        layout.addView(sendRow);
        layout.addView(status);

        AlertDialog dialog = new AlertDialog.Builder(activity)
                .setTitle("验证码登录")
                .setView(layout)
                .setPositiveButton("登录", null)
                .setNegativeButton("取消", null)
                .create();
        dialog.show();

        Button login = dialog.getButton(AlertDialog.BUTTON_POSITIVE);
        Button cancel = dialog.getButton(AlertDialog.BUTTON_NEGATIVE);
        styleAction(login, ui);
        styleAction(cancel, ui);

        Runnable tick = new Runnable() {
            @Override public void run() {
                if (!dialog.isShowing()) return;
                if (countdown[0] <= 0) {
                    send.setEnabled(true);
                    send.setText("获取验证码");
                    return;
                }
                countdown[0]--;
                send.setEnabled(false);
                send.setText(countdown[0] + "s");
                main.postDelayed(this, 1000);
            }
        };

        send.setOnClickListener(view -> {
            send.setEnabled(false);
            status.setText("正在发送验证码…");
            String number = phone.getText().toString().trim();
            LoginSupport.withCaptcha(activity, main, ticket, randstr,
                    (t, r) -> YktLogin.sendSmsCode(site, number, t, r),
                    () -> {
                        if (!dialog.isShowing()) return;
                        status.setText("验证码已发送，请查看短信");
                        countdown[0] = 60;
                        main.post(tick);
                    },
                    message -> {
                        if (!dialog.isShowing()) return;
                        send.setEnabled(true);
                        status.setText(message);
                    });
        });

        login.setOnClickListener(view -> {
            login.setEnabled(false);
            status.setText("正在登录…");
            String number = phone.getText().toString().trim();
            String sms = code.getText().toString().trim();
            LoginSupport.withCaptcha(activity, main, ticket, randstr,
                    (t, r) -> {
                        YktLogin.Session session = YktLogin.loginBySms(
                                activity.getApplicationContext(), site, number, sms, t, r);
                        main.post(() -> {
                            if (activity.isFinishing() || activity.isDestroyed()) return;
                            dialog.dismiss();
                            callback.onSuccess(session);
                        });
                    },
                    () -> {},
                    message -> {
                        if (!dialog.isShowing()) return;
                        login.setEnabled(true);
                        status.setText(message);
                    });
        });
    }

    /** 登录与取消用同一种文字按钮样式。 */
    private static void styleAction(Button button, Ui ui) {
        if (button == null) return;
        button.setAllCaps(false);
        button.setTextSize(14);
        button.setTextColor(ui.primary);
        button.setBackgroundColor(0x00000000);
    }
}
