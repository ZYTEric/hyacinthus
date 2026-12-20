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
    private static final int MAX_QR_ROUNDS = 6;
    /** 同一批未签账号连续扫满 3 轮仍未签上即熔断，避免被异常账号拖住。 */
    private static final int FUSE_ROUNDS = 3;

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
    private volatile boolean fused;
    private volatile boolean scanned;
    private volatile boolean enterOnClose;
    private volatile long lastDecode;
    private volatile String lessonId;
    private volatile String lastQr = "";
    /** 30 秒扫码中继窗口；为空表示这一轮还没开窗。 */
    private volatile String windowId;
    private int qrRounds;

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
        if (busy || fused) {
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
        if (!value.contains(QR_PATH) || busy || fused || value.equals(lastQr)) return;
        lastQr = value;
        scanned = true;
        busy = true;
        setStatus("签到中…");
        long scanAt = System.currentTimeMillis();
        String qr = value;
        worker.execute(() -> {
            if (BuildConfig.STANDALONE) {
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
                return;
            }
            // 第一次扫码开窗，之后每次二维码刷新都推进同一个 30 秒窗口，
            // 让云端用新码继续补签尚未签到的账号。
            Cloud.ScanWindow win = null;
            for (int attempt = 0; attempt < 2 && win == null; attempt++) {
                try {
                    win = windowId == null
                            ? Cloud.startScanWindow(activity.getApplicationContext(),
                                    session.userId(), classroomId, poolId, qr)
                            : Cloud.pushScanWindow(activity.getApplicationContext(),
                                    session.userId(), windowId, qr);
                } catch (Exception e) {
                    Log.d("QrScan", "window upload failed(" + attempt + "): " + e.getMessage());
                    // 窗口可能刚好过期：清掉 ID 后重开一个，别让这一轮白扫。
                    windowId = null;
                }
            }
            if (win != null) windowId = win.sessionId();
            // 本机账号没进云端代签池时，服务端不会给它签，必须自己直接签；
            // 必须在轮询前立刻签，否则会拖过二维码 8 秒有效期。
            // 云端仍会按课堂池给其他账号代签，保证「一人扫码，全课堂受益」。
            if (!Cloud.registered(activity.getApplicationContext(), session.userId())) {
                try {
                    LessonSession.Entry local = RainClassroom.joinByDynamicQr(
                            activity.getApplicationContext(), site, qr);
                    if (local != null) lessonId = local.lessonId;
                } catch (Exception e) {
                    Log.d("QrScan", "local join failed: " + e.getMessage());
                }
            }
            if (win != null) {
                for (int i = 0; i < 8; i++) {
                    if (win.expiresInMs() <= 0 || !win.running()) break;
                    try {
                        Thread.sleep(400);
                        win = Cloud.scanWindow(activity.getApplicationContext(),
                                session.userId(), win.sessionId());
                    } catch (Exception e) {
                        break;
                    }
                }
            }
            Cloud.Checkin mine = null;
            try {
                mine = Cloud.lastCheckin(activity.getApplicationContext(), session.userId());
            } catch (Exception ignored) {
                // 云端状态未知
            }
            boolean selfOk = mine != null && (mine.ok() || mine.ignored())
                    && mine.at() >= scanAt - 120_000L;
            if (mine != null && mine.at() >= scanAt - 120_000L
                    && mine.lessonId() != null && !mine.lessonId().trim().isEmpty()) {
                // 巡课已签到等情况下云端的本机签到可能不是 ok，但仍带着解析得到的课堂号，
                // 扫码完成后据此进入课堂即可。
                lessonId = mine.lessonId();
            }

            int total = win == null ? 0 : win.total();
            int remaining = win == null ? -1 : win.remaining();
            boolean allDone = win != null && !win.running() && (total == 0 || remaining <= 0);
            if (allDone) {
                String doneId = lessonId == null || lessonId.trim().isEmpty()
                        ? classroomId : lessonId;
                main.post(() -> {
                    if (!dialog.isShowing()) return;
                    status.setText("扫码完成");
                    dismissThenDone(doneId);
                });
                return;
            }

            if (win == null) {
                // 已经本机签过（未注册账号的即时补签）：直接完成，不再重复入课。
                if (lessonId != null) {
                    String doneId = lessonId;
                    main.post(() -> {
                        if (!dialog.isShowing()) return;
                        status.setText("扫码完成");
                        dismissThenDone(doneId);
                    });
                    return;
                }
                // 云端不可用或窗口查询失败：本机兜底签到
                LessonSession.Entry local = null;
                try {
                    local = RainClassroom.joinByDynamicQr(activity.getApplicationContext(), site, qr);
                } catch (Exception e) {
                    Log.d("QrScan", "local join failed: " + e.getMessage());
                }
                if (local != null) {
                    lessonId = local.lessonId;
                    String doneId = local.lessonId;
                    main.post(() -> {
                        if (!dialog.isShowing()) return;
                        status.setText("扫码完成");
                        dismissThenDone(doneId);
                    });
                    return;
                }
                main.post(() -> {
                    if (!dialog.isShowing()) return;
                    busy = false;
                    status.setText("服务暂不可用，请重试或使用巡课签到");
                });
                return;
            }

            // 窗口仍开着且还有账号没签上：继续对准屏幕，等老师二维码轮换后用新码补签。
            qrRounds++;
            boolean canRetry = win.expiresInMs() > 0 && qrRounds < MAX_QR_ROUNDS;
            // 同一个未签账号已经跟着这 3 轮二维码全部尝试过仍未签上：不再等待，直接熔断。
            boolean tailFused = qrRounds >= FUSE_ROUNDS;
            if (tailFused) {
                fused = true;
                if (windowId != null) {
                    try {
                        Cloud.closeScanWindow(activity.getApplicationContext(),
                                session.userId(), windowId);
                    } catch (Exception e) {
                        Log.d("QrScan", "close window failed: " + e.getMessage());
                    }
                    windowId = null;
                }
                if (selfOk) {
                    String doneId = lessonId == null || lessonId.trim().isEmpty()
                            ? classroomId : lessonId;
                    main.post(() -> {
                        if (!dialog.isShowing()) return;
                        status.setText("扫码完成");
                        dismissThenDone(doneId);
                    });
                    return;
                }
                if (SignPrefs.patrol(activity, session.userId())) {
                    main.post(() -> {
                        if (!dialog.isShowing()) return;
                        status.setText("正在通过巡课签到入课…");
                    });
                    try {
                        LessonSession.Entry entry = RainClassroom.checkInByPatrol(
                                activity.getApplicationContext(), site, classroomId);
                        String doneId = entry != null && entry.lessonId != null
                                && !entry.lessonId.trim().isEmpty()
                                ? entry.lessonId : classroomId;
                        lessonId = doneId;
                        main.post(() -> {
                            if (!dialog.isShowing()) return;
                            status.setText("已通过巡课签到入课");
                            dismissThenDone(doneId);
                        });
                        return;
                    } catch (Exception e) {
                        Log.d("QrScan", "patrol fallback failed: " + e.getMessage());
                    }
                }
                main.post(() -> {
                    if (!dialog.isShowing()) return;
                    busy = false;
                    enterOnClose = true;
                    status.setText("扫码窗口已关闭，可进入课堂");
                    close.setText("进入课堂");
                });
                return;
            }

            main.post(() -> {
                if (!dialog.isShowing()) return;
                busy = false;
                status.setText(canRetry
                        ? "已识别二维码，请继续对准屏幕等待下一张"
                        : "本轮扫码已结束，可进入课堂");
                if (!canRetry) {
                    enterOnClose = true;
                    close.setText("进入课堂");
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
        String id = lessonId;
        if (enterOnClose && (id == null || id.trim().isEmpty())) id = classroomId;
        dialog.dismiss();
        if (id != null && !id.trim().isEmpty() && onDone != null) onDone.run(id);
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
