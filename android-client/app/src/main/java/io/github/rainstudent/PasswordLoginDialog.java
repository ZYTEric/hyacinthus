package io.github.rainstudent;

import android.app.Activity;
import android.app.AlertDialog;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.TextView;

/** 账密登录：手机号/邮箱 + 密码。 */
final class PasswordLoginDialog {
    interface Callback {
        void onSuccess(YktLogin.Session session);
    }

    private PasswordLoginDialog() {}

    static void show(Activity activity, String site, Callback callback) {
        Ui ui = Ui.of(activity);
        Handler main = new Handler(Looper.getMainLooper());
        String[] ticket = {""};
        String[] randstr = {""};

        android.widget.EditText account = new android.widget.EditText(activity);
        account.setHint("手机号或邮箱");
        account.setInputType(InputType.TYPE_CLASS_TEXT);
        account.setSingleLine(true);
        account.setTextSize(16);

        android.widget.EditText password = new android.widget.EditText(activity);
        password.setHint("密码");
        password.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        password.setSingleLine(true);
        password.setTextSize(16);

        TextView status = ui.body(activity, "", ui.onSurfaceVariant, 12);
        status.setPadding(0, Ui.dp(activity, 8), 0, 0);

        LinearLayout layout = new LinearLayout(activity);
        layout.setOrientation(LinearLayout.VERTICAL);
        layout.setPadding(Ui.dp(activity, 20), Ui.dp(activity, 8), Ui.dp(activity, 20), 0);
        layout.addView(account);
        layout.addView(password);
        layout.addView(status);

        AlertDialog dialog = new AlertDialog.Builder(activity)
                .setTitle("密码登录")
                .setView(layout)
                .setPositiveButton("登录", null)
                .setNegativeButton("取消", null)
                .create();
        dialog.show();

        Button login = dialog.getButton(AlertDialog.BUTTON_POSITIVE);
        Button cancel = dialog.getButton(AlertDialog.BUTTON_NEGATIVE);
        styleAction(login, ui);
        styleAction(cancel, ui);
        login.setOnClickListener(view -> {
            login.setEnabled(false);
            status.setText("正在登录…");
            String name = account.getText().toString().trim();
            String secret = password.getText().toString();
            LoginSupport.withCaptcha(activity, main, ticket, randstr,
                    (t, r) -> {
                        YktLogin.Session session = YktLogin.loginByPassword(
                                activity.getApplicationContext(), site, name, secret, t, r);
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
