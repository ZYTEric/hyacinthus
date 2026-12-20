package io.github.rainstudent;

import android.app.Activity;
import android.app.Dialog;
import android.content.Intent;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.drawable.ColorDrawable;
import android.graphics.drawable.GradientDrawable;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import android.view.GestureDetector;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.ScaleGestureDetector;
import android.view.Window;
import android.view.WindowManager;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

import androidx.camera.core.Camera;
import androidx.camera.core.CameraSelector;
import androidx.camera.core.FocusMeteringAction;
import androidx.camera.core.ImageAnalysis;
import androidx.camera.core.ImageProxy;
import androidx.camera.core.Preview;
import androidx.camera.lifecycle.ProcessCameraProvider;
import androidx.camera.view.PreviewView;
import androidx.core.content.ContextCompat;
import androidx.lifecycle.LifecycleOwner;

import com.google.zxing.BarcodeFormat;
import com.google.zxing.BinaryBitmap;
import com.google.zxing.DecodeHintType;
import com.google.zxing.MultiFormatReader;
import com.google.zxing.PlanarYUVLuminanceSource;
import com.google.zxing.Result;
import com.google.zxing.common.HybridBinarizer;

import java.nio.ByteBuffer;
import java.util.EnumMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;

/**
 * 签到扫码弹窗：不离开首页，卡片内嵌相机预览，支持点按对焦与双指缩放。
 * 扫到本课动态码后先让云端 fan-out，再本机即时签到；云端确认后自动关闭。
 */
final class QrScanDialog {
    interface OnDone {
        void run(String lessonId);
    }

    private static final String QR_PATH = "/api/v3/lesson/check-in/dynamic-qr-code";

    private final Activity activity;
    private final String site;
    private final String classroomId;
    /** 稳定的课程/课堂 ID（lesson.classroomId），用于云端签到池匹配。 */
    private final String poolId;
    private final OnDone onDone;
    private final Runnable onPatrol;
    private final Dialog dialog;
    private Runnable onDismiss;
    private final PreviewView previewView;
    private final TextView status;
    /** 扫码框底部右侧的“取消”，窗口结束后会变成“进入课堂”。 */
    private final TextView close;
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private final ExecutorService cameraExecutor = Executors.newSingleThreadExecutor();
    private final MultiFormatReader reader = new MultiFormatReader();
    private final Handler main = new Handler(Looper.getMainLooper());
    private final YktLogin.Session session;

    private ProcessCameraProvider provider;
    private Camera camera;
    private volatile boolean busy;
    private volatile boolean scanned;
    private volatile long lastDecode;
    private volatile String lessonId;
    private volatile String lastQr = "";

    static QrScanDialog show(Activity activity, String site, String classroomId, String poolId,
                             OnDone onDone, Runnable onPatrol) {
        return new QrScanDialog(activity, site, classroomId, poolId, onDone, onPatrol);
    }

    void setOnDismiss(Runnable listener) {
        this.onDismiss = listener;
    }

    boolean isShowing() {
        return dialog.isShowing();
    }

    void dismiss() {
        if (dialog.isShowing()) dialog.dismiss();
    }

    private QrScanDialog(Activity activity, String site, String classroomId, String poolId,
                         OnDone onDone, Runnable onPatrol) {
        this.activity = activity;
        this.site = site;
        this.classroomId = classroomId;
        this.poolId = poolId == null ? "" : poolId;
        this.onDone = onDone;
        this.onPatrol = onPatrol;
        this.session = YktLogin.load(activity);
        this.dialog = new Dialog(activity);
        Ui ui = Ui.of(activity);
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE);

        FrameLayout root = new FrameLayout(activity);
        dialog.setContentView(root);

        LinearLayout card = new LinearLayout(activity);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(dp(18), dp(16), dp(18), dp(16));
        GradientDrawable background = new GradientDrawable();
        background.setColor(ui.surface);
        background.setCornerRadius(dp(28));
        card.setBackground(background);
        FrameLayout.LayoutParams cardParams = new FrameLayout.LayoutParams(-1, -2);
        cardParams.gravity = Gravity.CENTER;
        cardParams.leftMargin = dp(24);
        cardParams.rightMargin = dp(24);
        root.addView(card, cardParams);

        card.addView(ui.title(activity, "扫码签到", 18));
        status = ui.body(activity, "对准屏幕上的动态二维码", ui.onSurfaceVariant, 13);
        status.setPadding(0, dp(4), 0, dp(10));
        card.addView(status);

        previewView = new PreviewView(activity);
        previewView.setScaleType(PreviewView.ScaleType.FILL_CENTER);
        previewView.setClipToOutline(true);
        GradientDrawable previewBg = new GradientDrawable();
        previewBg.setColor(0xff111111);
        previewBg.setCornerRadius(dp(20));
        previewView.setBackground(previewBg);
        card.addView(previewView, new LinearLayout.LayoutParams(-1, previewHeight()));

        LinearLayout footer = new LinearLayout(activity);
        footer.setOrientation(LinearLayout.HORIZONTAL);
        footer.setGravity(Gravity.CENTER_VERTICAL);
        footer.setPadding(0, dp(6), 0, 0);
        footer.addView(ui.tonal(activity, "使用巡课签到", this::patrol),
                new LinearLayout.LayoutParams(-2, -2));
        footer.addView(new android.view.View(activity),
                new LinearLayout.LayoutParams(0, 1, 1));
        close = ui.text(activity, "取消", this::close);
        close.setGravity(Gravity.CENTER_VERTICAL | Gravity.END);
        footer.addView(close, new LinearLayout.LayoutParams(-2, -2));
        card.addView(footer, new LinearLayout.LayoutParams(-1, -2));

        attachGestures();

        Window window = dialog.getWindow();
        if (window != null) {
            window.setBackgroundDrawable(new ColorDrawable(Color.TRANSPARENT));
            window.addFlags(WindowManager.LayoutParams.FLAG_DIM_BEHIND);
            window.setDimAmount(0.55f);
            window.setLayout(WindowManager.LayoutParams.MATCH_PARENT,
                    WindowManager.LayoutParams.MATCH_PARENT);
        }
        dialog.setCanceledOnTouchOutside(false);
        dialog.setOnDismissListener(view -> {
            release();
            if (onDismiss != null) onDismiss.run();
        });
        dialog.show();

        if (session == null) {
            status.setText("请先登录雨课堂");
        } else {
            startCamera();
        }
    }

    /** 横竖屏切换时不重建 Activity，保持相机与云端上传任务连续；同时让预览高度适配横屏。 */
    void onConfigurationChanged() {
        if (!dialog.isShowing()) return;
        android.view.ViewGroup.LayoutParams params = previewView.getLayoutParams();
        if (params != null) {
            params.height = previewHeight();
            previewView.setLayoutParams(params);
        }
        Window window = dialog.getWindow();
        if (window != null) {
            window.setLayout(WindowManager.LayoutParams.MATCH_PARENT,
                    WindowManager.LayoutParams.MATCH_PARENT);
        }
    }

    private int previewHeight() {
        Configuration config = activity.getResources().getConfiguration();
        if (config.orientation == Configuration.ORIENTATION_LANDSCAPE) {
            int screenHeight = activity.getResources().getDisplayMetrics().heightPixels;
            return Math.max(dp(120), Math.min(dp(420), screenHeight - dp(250)));
        }
        return dp(420);
    }

    private void attachGestures() {
        GestureDetector taps = new GestureDetector(activity,
                new GestureDetector.SimpleOnGestureListener() {
                    @Override public boolean onSingleTapUp(MotionEvent event) {
                        focusAt(event.getX(), event.getY());
                        return true;
                    }
                });
        ScaleGestureDetector scale = new ScaleGestureDetector(activity,
                new ScaleGestureDetector.SimpleOnScaleGestureListener() {
                    @Override public boolean onScale(ScaleGestureDetector detector) {
                        zoomBy(detector.getScaleFactor());
                        return true;
                    }
                });
        previewView.setOnTouchListener((view, event) -> {
            taps.onTouchEvent(event);
            scale.onTouchEvent(event);
            return true;
        });
    }

    private void focusAt(float x, float y) {
        if (camera == null) return;
        try {
            FocusMeteringAction action = new FocusMeteringAction.Builder(
                    previewView.getMeteringPointFactory().createPoint(x, y),
                    FocusMeteringAction.FLAG_AF | FocusMeteringAction.FLAG_AE)
                    .setAutoCancelDuration(3, TimeUnit.SECONDS)
                    .build();
            camera.getCameraControl().startFocusAndMetering(action);
        } catch (Exception ignored) {
            // 对焦失败不影响解码
        }
    }

    private void zoomBy(float factor) {
        if (camera == null) return;
        try {
            var state = camera.getCameraInfo().getZoomState().getValue();
            if (state == null) return;
            float target = Math.max(1f, Math.min(state.getMaxZoomRatio(), state.getZoomRatio() * factor));
            camera.getCameraControl().setZoomRatio(target);
        } catch (Exception ignored) {
            // 部分机型不支持变焦
        }
    }

    private void startCamera() {
        var future = ProcessCameraProvider.getInstance(activity);
        future.addListener(() -> {
            try {
                provider = future.get();
                Preview preview = new Preview.Builder().build();
                preview.setSurfaceProvider(previewView.getSurfaceProvider());
                ImageAnalysis analysis = new ImageAnalysis.Builder()
                        .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                        .build();
                analysis.setAnalyzer(cameraExecutor, this::analyze);
                provider.unbindAll();
                if (!(activity instanceof LifecycleOwner owner)) {
                    status.setText("相机不可用");
                    return;
                }
                camera = provider.bindToLifecycle(owner, CameraSelector.DEFAULT_BACK_CAMERA,
                        preview, analysis);
            } catch (Exception e) {
                status.setText("相机不可用");
            }
        }, ContextCompat.getMainExecutor(activity));
    }

    private void analyze(ImageProxy image) {
        if (busy) {
            image.close();
            return;
        }
        long now = System.currentTimeMillis();
        if (now - lastDecode < 120) {
            image.close();
            return;
        }
        lastDecode = now;
        try {
            ImageProxy.PlaneProxy plane = image.getPlanes()[0];
            ByteBuffer buffer = plane.getBuffer();
            int width = image.getWidth();
            int height = image.getHeight();
            int rowStride = plane.getRowStride();
            byte[] data = new byte[width * height];
            byte[] row = new byte[rowStride];
            int offset = 0;
            for (int y = 0; y < height; y++) {
                buffer.position(y * rowStride);
                int length = Math.min(rowStride, buffer.remaining());
                buffer.get(row, 0, length);
                System.arraycopy(row, 0, data, offset, Math.min(width, length));
                offset += width;
            }
            Map<DecodeHintType, Object> hints = new EnumMap<>(DecodeHintType.class);
            hints.put(DecodeHintType.POSSIBLE_FORMATS, List.of(BarcodeFormat.QR_CODE));
            reader.setHints(hints);
            PlanarYUVLuminanceSource source = new PlanarYUVLuminanceSource(
                    data, width, height, 0, 0, width, height, false);
            Result result = reader.decodeWithState(new BinaryBitmap(new HybridBinarizer(source)));
            if (result != null) onQr(result.getText());
        } catch (Exception ignored) {
            // 帧内没有二维码
        } finally {
            reader.reset();
            image.close();
        }
    }

    private void onQr(String value) {
        if (!value.contains(QR_PATH) || busy || value.equals(lastQr)) return;
        lastQr = value;
        scanned = true;
        busy = true;
        setStatus("签到中…");
        String qr = value;
        worker.execute(() -> {
            // 单机版没有云端共享：扫到动态码后直接用本机账号完成 ticket 校验与签到。
            LessonSession.Entry local = null;
            try {
                local = RainClassroom.joinByDynamicQr(
                        activity.getApplicationContext(), site, qr);
            } catch (Exception e) {
                Log.d("QrScan", "local join failed: " + e.getMessage());
            }
            final LessonSession.Entry entry = local;
            main.post(() -> {
                if (!dialog.isShowing()) return;
                if (entry != null) {
                    lessonId = entry.lessonId;
                    status.setText("扫码完成");
                    dismissThenDone(entry.lessonId);
                } else {
                    busy = false;
                    status.setText("签到失败，请对准屏幕重试");
                }
            });
        });
    }

    private void dismissThenDone(String id) {
        main.postDelayed(() -> {
            if (dialog.isShowing()) dialog.dismiss();
            if (onDone != null) onDone.run(id);
        }, 500);
    }

    private void close() {
        dialog.dismiss();
    }

    private void patrol() {
        if (onPatrol != null) onPatrol.run();
    }

    private void setStatus(String text) {
        activity.runOnUiThread(() -> status.setText(text));
    }

    private void release() {
        try {
            if (provider != null) provider.unbindAll();
        } catch (Exception ignored) {
            // 已解绑
        }
        worker.shutdownNow();
        cameraExecutor.shutdownNow();
        try {
            reader.reset();
        } catch (Exception ignored) {
            // 忽略
        }
    }

    private int dp(int value) {
        return Ui.dp(activity, value);
    }
}
