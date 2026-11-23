package io.github.rainstudent;

import android.app.Activity;
import android.app.AlertDialog;
import android.graphics.Typeface;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.inputmethod.InputMethodManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;

import java.io.IOException;
import java.util.concurrent.atomic.AtomicBoolean;

/** Phone + SMS or phone + password login, matching the official app login endpoint. */
final class PhoneLoginDialog {
    interface Done {
        void onSuccess(YktLogin.Session session);
    }

    private PhoneLoginDialog() {}

    static void show(Activity activity, String site, Done done) {
        Ui ui = Ui.of(activity);
        LinearLayout root = new LinearLayout(activity);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(Ui.dp(activity, 20), Ui.dp(activity, 8),
                Ui.dp(activity, 20), Ui.dp(activity, 4));
        root.setBackgroundColor(ui.surface);

        LinearLayout segments = new LinearLayout(activity);
        segments.setOrientation(LinearLayout.HORIZONTAL);
        TextView smsTab = segment(activity, ui, "短信验证码");
        TextView pwdTab = segment(activity, ui, "账号密码");
        segments.addView(smsTab, new LinearLayout.LayoutParams(0, -2, 1));
        segments.addView(pwdTab, new LinearLayout.LayoutParams(0, -2, 1));
        root.addView(segments);

        EditText phone = new EditText(activity);
        phone.setHint("雨课堂绑定手机号");
        phone.setInputType(InputType.TYPE_CLASS_PHONE);
        phone.setSingleLine(true);
        phone.setTextColor(ui.onSurface);
        phone.setTextSize(16);
        root.addView(phone);

        LinearLayout codeRow = new LinearLayout(activity);
        codeRow.setGravity(Gravity.CENTER_VERTICAL);
        EditText code = new EditText(activity);
        code.setHint("短信验证码");
        code.setInputType(InputType.TYPE_CLASS_NUMBER);
        code.setSingleLine(true);
        code.setTextColor(ui.onSurface);
        codeRow.addView(code, new LinearLayout.LayoutParams(0, -2, 1));
        Button sendCode = ui.text(activity, "获取验证码", () -> {
        });
        codeRow.addView(sendCode);
        root.addView(codeRow);

        EditText password = new EditText(activity);
        password.setHint("雨课堂密码");
        password.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
        password.setSingleLine(true);
        password.setTextColor(ui.onSurface);
        password.setVisibility(LinearLayout.GONE);
        root.addView(password);

        TextView hint = ui.body(activity,
                "登录使用官方 App 接口，需要先通过腾讯安全验证。", ui.onSurfaceVariant, 12);
        hint.setPadding(0, Ui.dp(activity, 8), 0, 0);
        root.addView(hint);

        final boolean[] smsMode = {true};
        Runnable applyMode = () -> {
            boolean sms = smsMode[0];
            codeRow.setVisibility(sms ? LinearLayout.VISIBLE : LinearLayout.GONE);
            password.setVisibility(sms ? LinearLayout.GONE : LinearLayout.VISIBLE);
            smsTab.setBackground(ui.rounded(sms ? ui.primaryContainer : 0x00000000, 18, activity));
            smsTab.setTextColor(sms ? ui.onPrimaryContainer : ui.onSurfaceVariant);
            smsTab.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
            pwdTab.setBackground(ui.rounded(sms ? 0x00000000 : ui.primaryContainer, 18, activity));
            pwdTab.setTextColor(sms ? ui.onSurfaceVariant : ui.onPrimaryContainer);
            pwdTab.setTypeface(Typeface.create("sans-serif-medium", Typeface.NORMAL));
        };
        smsTab.setOnClickListener(view -> {
            smsMode[0] = true;
            applyMode.run();
        });
        pwdTab.setOnClickListener(view -> {
            smsMode[0] = false;
            applyMode.run();
        });
        applyMode.run();

        AlertDialog dialog = new AlertDialog.Builder(activity)
                .setTitle("手机号登录")
                .setView(root)
                .setPositiveButton("登录", null)
                .setNegativeButton("取消", null)
                .create();
        AtomicBoolean busy = new AtomicBoolean(false);
        dialog.show();
        dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(view -> {
            if (busy.get()) return;
            String number = phone.getText().toString().trim();
            if (!number.matches("^1[3-9]\\d{9}$")) {
                hint.setText("请输入有效的 11 位手机号");
                return;
            }
            boolean sms = smsMode[0];
            String value = sms ? code.getText().toString().trim()
                    : password.getText().toString();
            if (value.isBlank()) {
                hint.setText(sms ? "请输入短信验证码" : "请输入雨课堂密码");
                return;
            }
            hint.setText("正在进行安全验证…");
            hideKeyboard(activity, sms ? code : password);
            CaptchaDialog.show(activity, new CaptchaDialog.Listener() {
                @Override public void onTicket(String ticket, String rand) {
                    if (!busy.compareAndSet(false, true)) return;
                    hint.setText("正在登录…");
                    dialog.getButton(AlertDialog.BUTTON_POSITIVE).setEnabled(false);
                    new Thread(() -> {
                        try {
                            YktLogin.Session session = sms
                                    ? YktLogin.loginBySms(activity, site, number, value, ticket, rand)
                                    : YktLogin.loginByPassword(activity, site, number, value, ticket, rand);
                            activity.runOnUiThread(() -> {
                                busy.set(false);
                                dialog.dismiss();
                                Toast.makeText(activity,
                                        "登录成功：" + (session.name().isBlank()
                                                ? session.userId() : session.name()),
                                        Toast.LENGTH_SHORT).show();
                                done.onSuccess(session);
                            });
                        } catch (IOException | RuntimeException error) {
                            activity.runOnUiThread(() -> {
                                busy.set(false);
                                dialog.getButton(AlertDialog.BUTTON_POSITIVE).setEnabled(true);
                                hint.setText(error.getMessage() == null ? "登录失败，请重试" : error.getMessage());
                            });
                        }
                    }, "ykt-phone-login").start();
                }

                @Override public void onCancel() {
                    hint.setText("已取消安全验证");
                }
            });
        });

        sendCode.setOnClickListener(view -> {
            String number = phone.getText().toString().trim();
            if (!number.matches("^1[3-9]\\d{9}$")) {
                hint.setText("请输入有效的 11 位手机号");
                return;
            }
            hint.setText("正在进行安全验证…");
            hideKeyboard(activity, phone);
            CaptchaDialog.show(activity, new CaptchaDialog.Listener() {
                @Override public void onTicket(String ticket, String rand) {
                    hint.setText("正在发送验证码…");
                    new Thread(() -> {
                        try {
                            YktLogin.sendSmsCode(activity, site, number, ticket, rand);
                            activity.runOnUiThread(() -> hint.setText("验证码已发送到手机"));
                        } catch (IOException | RuntimeException error) {
                            activity.runOnUiThread(() -> hint.setText(
                                    error.getMessage() == null ? "发送失败，请重试" : error.getMessage()));
                        }
                    }, "ykt-sms-code").start();
                }

                @Override public void onCancel() {
                    hint.setText("已取消安全验证");
                }
            });
        });
    }

    private static void hideKeyboard(Activity activity, View view) {
        InputMethodManager manager = (InputMethodManager)
                activity.getSystemService(Activity.INPUT_METHOD_SERVICE);
        if (manager == null || view == null) return;
        manager.hideSoftInputFromWindow(view.getWindowToken(), 0);
        view.clearFocus();
    }

    private static TextView segment(Activity activity, Ui ui, String text) {
        TextView view = new TextView(activity);
        view.setText(text);
        view.setTextSize(14);
        view.setGravity(Gravity.CENTER);
        view.setPadding(0, Ui.dp(activity, 10), 0, Ui.dp(activity, 10));
        view.setTextColor(ui.onSurfaceVariant);
        return view;
    }
}
