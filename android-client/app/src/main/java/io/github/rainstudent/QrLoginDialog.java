package io.github.rainstudent;

import android.app.Activity;
import android.app.AlertDialog;
import android.graphics.Bitmap;
import android.view.Gravity;
import android.widget.Button;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

import java.io.IOException;
import java.util.concurrent.atomic.AtomicBoolean;

/** Shared QR login dialog used by the settings page. */
final class QrLoginDialog {
    interface Callback {
        void onSuccess(YktLogin.Session session);
    }

    private QrLoginDialog() {}

    static void show(Activity activity, String site, Callback callback) {
        Ui ui = Ui.of(activity);
        AtomicBoolean cancelled = new AtomicBoolean(false);
        ImageView image = new ImageView(activity);
        image.setScaleType(ImageView.ScaleType.FIT_CENTER);
        int size = Ui.dp(activity, 220);
        image.setLayoutParams(new LinearLayout.LayoutParams(size, size));
        TextView status = new TextView(activity);
        status.setText("正在获取登录二维码…");
        status.setTextColor(ui.onSurfaceVariant);
        status.setGravity(Gravity.CENTER);
        status.setPadding(0, Ui.dp(activity, 12), 0, 0);

        LinearLayout layout = new LinearLayout(activity);
        layout.setOrientation(LinearLayout.VERTICAL);
        layout.setGravity(Gravity.CENTER_HORIZONTAL);
        layout.setPadding(Ui.dp(activity, 12), Ui.dp(activity, 12), Ui.dp(activity, 12), 0);
        layout.addView(image);
        layout.addView(status);
        Button byPassword = ui.text(activity, "密码登录", () -> {});
        Button bySms = ui.text(activity, "验证码登录", () -> {});
        LinearLayout alternatives = new LinearLayout(activity);
        alternatives.setGravity(Gravity.CENTER);
        alternatives.addView(byPassword);
        alternatives.addView(bySms);
        layout.addView(alternatives);

        AlertDialog dialog = new AlertDialog.Builder(activity)
                .setTitle("扫码登录雨课堂").setView(layout)
                .setNegativeButton("取消", null).create();
        dialog.setOnDismissListener(ignored -> cancelled.set(true));
        byPassword.setOnClickListener(view -> {
            dialog.dismiss();
            PasswordLoginDialog.show(activity, site, session -> callback.onSuccess(session));
        });
        bySms.setOnClickListener(view -> {
            dialog.dismiss();
            SmsLoginDialog.show(activity, site, session -> callback.onSuccess(session));
        });
        dialog.show();

        new Thread(() -> {
            try {
                while (!cancelled.get() && !activity.isFinishing() && !activity.isDestroyed()) {
                    YktLogin.Qr qr = YktLogin.start(site);
                    Bitmap bitmap = YktLogin.image(qr.imageUrl());
                    activity.runOnUiThread(() -> {
                        if (cancelled.get()) return;
                        image.setImageBitmap(bitmap);
                        status.setText("请使用微信扫描二维码登录");
                    });
                    YktLogin.Session session;
                    try {
                        session = YktLogin.poll(activity.getApplicationContext(), site,
                                qr.token(), cancelled);
                    } catch (YktLogin.ExpiredException e) {
                        activity.runOnUiThread(() -> status.setText("二维码已失效，正在刷新…"));
                        continue;
                    }
                    activity.runOnUiThread(() -> {
                        if (activity.isFinishing() || activity.isDestroyed()) return;
                        dialog.dismiss();
                        callback.onSuccess(session);
                    });
                    return;
                }
            } catch (IOException e) {
                activity.runOnUiThread(() -> {
                    if (!cancelled.get()) {
                        status.setText(e.getMessage() == null ? "扫码登录失败" : e.getMessage());
                    }
                });
            }
        }, "ykt-login").start();
    }
}
