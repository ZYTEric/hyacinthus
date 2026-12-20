package io.github.rainstudent;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.pm.Signature;
import android.content.pm.SigningInfo;
import android.net.Uri;
import android.os.Build;
import android.provider.Settings;
import android.widget.Toast;

import androidx.core.content.FileProvider;

import com.google.android.material.dialog.MaterialAlertDialogBuilder;

import org.json.JSONObject;

import java.io.File;
import java.security.MessageDigest;
import java.util.HashSet;
import java.util.Set;

/** 云端 OTA：检查版本、下载 APK、校验签名后交给系统安装。 */
final class Ota {
    private Ota() {}
    private static final String EXPECTED_PACKAGE = "com.hyacinthus.rainclassroom";

    static void check(Activity activity) {
        if (!Cloud.configured(activity)) return;
        new Thread(() -> {
            try {
                JSONObject response = Cloud.otaLatest(activity.getApplicationContext());
                JSONObject ota = response.optJSONObject("ota");
                if (ota == null) return;
                int versionCode = ota.optInt("versionCode", 0);
                String apk = ota.optString("apk", "");
                if (versionCode <= BuildConfig.VERSION_CODE || apk.trim().isEmpty()) return;
                activity.runOnUiThread(() -> prompt(activity, ota, apk));
            } catch (Exception ignored) {
                // 离线或服务不可用时静默跳过
            }
        }, "ota-check").start();
    }

    private static void prompt(Activity activity, JSONObject ota, String apk) {
        if (activity.isFinishing() || activity.isDestroyed()) return;
        String version = ota.optString("versionName", "");
        String changelog = ota.optString("changelog", "");
        boolean force = ota.optBoolean("force", false);
        MaterialAlertDialogBuilder builder = new MaterialAlertDialogBuilder(activity)
                .setTitle("发现新版本 " + version)
                .setMessage(changelog.trim().isEmpty() ? "建议更新到最新版本。" : changelog)
                .setPositiveButton("下载并安装", (dialog, which) -> download(activity, apk));
        if (!force) builder.setNegativeButton("稍后", null);
        builder.setCancelable(!force).show();
    }

    private static void download(Activity activity, String apk) {
        File dir = new File(activity.getExternalFilesDir(null), "ota");
        if (!dir.exists() && !dir.mkdirs()) {
            Toast.makeText(activity, "无法创建下载目录", Toast.LENGTH_SHORT).show();
            return;
        }
        File target = new File(dir, "update.apk");
        MaterialAlertDialogBuilder progress = new MaterialAlertDialogBuilder(activity)
                .setTitle("正在下载更新")
                .setMessage("0%")
                .setCancelable(false);
        androidx.appcompat.app.AlertDialog dialog = progress.show();
        new Thread(() -> {
            try {
                Cloud.downloadOta(activity.getApplicationContext(), apk, target, (done, total) -> {
                    int percent = total > 0 ? Math.min(100, done * 100 / total) : 0;
                    activity.runOnUiThread(() -> dialog.setMessage(percent + "%"));
                });
                // 下载完成后必须核对包名与签名指纹：服务端被篡改或清单被换时不能把任意 APK 交给系统安装。
                if (!signatureMatches(activity.getPackageManager(), target)) {
                    //noinspection ResultOfMethodCallIgnored
                    target.delete();
                    activity.runOnUiThread(() -> {
                        dialog.dismiss();
                        Toast.makeText(activity, "安装包签名校验失败，已取消更新", Toast.LENGTH_LONG).show();
                    });
                    return;
                }
                activity.runOnUiThread(() -> {
                    dialog.dismiss();
                    install(activity, target);
                });
            } catch (Exception e) {
                activity.runOnUiThread(() -> {
                    dialog.dismiss();
                    Toast.makeText(activity,
                            e.getMessage() == null ? "下载失败" : e.getMessage(),
                            Toast.LENGTH_LONG).show();
                });
            }
        }, "ota-download").start();
    }

    /** 安装包必须是同一包名且签名证书与当前运行版本一致，否则拒绝安装。 */
    private static boolean signatureMatches(PackageManager pm, File apk) {
        try {
            PackageInfo archive = pm.getPackageArchiveInfo(apk.getAbsolutePath(),
                    PackageManager.GET_SIGNING_CERTIFICATES);
            PackageInfo current = pm.getPackageInfo(EXPECTED_PACKAGE,
                    PackageManager.GET_SIGNING_CERTIFICATES);
            if (archive == null || current == null) return false;
            if (!EXPECTED_PACKAGE.equals(archive.packageName)) return false;
            Set<String> expected = signerDigests(current);
            return !expected.isEmpty() && expected.equals(signerDigests(archive));
        } catch (Exception e) {
            return false;
        }
    }

    private static Set<String> signerDigests(PackageInfo info) {
        Set<String> digests = new HashSet<>();
        SigningInfo signing = info.signingInfo;
        Signature[] signatures = null;
        if (signing != null) {
            signatures = signing.hasMultipleSigners()
                    ? signing.getApkContentsSigners()
                    : signing.getSigningCertificateHistory();
        }
        if (signatures == null && info.signatures != null) signatures = info.signatures;
        if (signatures == null) return digests;
        for (Signature signature : signatures) {
            try {
                MessageDigest sha = MessageDigest.getInstance("SHA-256");
                byte[] hash = sha.digest(signature.toByteArray());
                StringBuilder hex = new StringBuilder();
                for (byte b : hash) hex.append(String.format("%02x", b));
                digests.add(hex.toString());
            } catch (Exception ignored) {
                // 单个证书解析失败按不匹配处理
            }
        }
        return digests;
    }

    private static void install(Activity activity, File apk) {
        if (!activity.getPackageManager().canRequestPackageInstalls()) {
            try {
                Intent intent = new Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:" + activity.getPackageName()));
                activity.startActivity(intent);
                Toast.makeText(activity, "请允许安装未知应用后重新点击更新", Toast.LENGTH_LONG).show();
            } catch (Exception e) {
                Toast.makeText(activity, "请在系统设置中允许安装未知应用", Toast.LENGTH_LONG).show();
            }
            return;
        }
        Uri uri = FileProvider.getUriForFile(activity,
                activity.getPackageName() + ".files", apk);
        Intent intent = new Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION | Intent.FLAG_ACTIVITY_NEW_TASK);
        activity.startActivity(intent);
    }
}
