package io.github.rainstudent;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.os.Build;
import android.os.Handler;
import android.os.HandlerThread;
import android.os.IBinder;
import android.os.PowerManager;

import androidx.core.app.NotificationCompat;
import androidx.core.content.ContextCompat;

import java.io.IOException;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;

/**
 * 本机自动签到前台服务：页面挂起、锁屏或退到后台时仍按延迟用巡课入口（91/92）签到。
 * 完全在本机执行，不依赖云端共享。
 */
public final class AutoSignService extends Service {
    private static final String CHANNEL = "auto-sign";
    private static final int NOTICE_ID = 0x51A7;
    private static final long POLL_MS = 3000L;

    private HandlerThread thread;
    private Handler handler;
    private PowerManager.WakeLock wakeLock;
    private final Map<String, Long> firstSeen = new HashMap<>();
    private final Set<String> attempted = new HashSet<>();
    private volatile boolean polling;
    private String currentUser = "";

    private final Runnable tick = new Runnable() {
        @Override public void run() {
            if (!polling) return;
            pollOnce();
            if (handler != null && polling) handler.postDelayed(this, POLL_MS);
        }
    };

    /** 按当前账号的开关同步服务状态。 */
    static void sync(Context context) {
        YktLogin.Session session = YktLogin.load(context);
        boolean enabled = session != null
                && SignPrefs.auto(context, session.userId())
                && SignPrefs.patrol(context, session.userId());
        if (enabled) start(context);
        else stop(context);
    }

    static void start(Context context) {
        try {
            ContextCompat.startForegroundService(context, new Intent(context, AutoSignService.class));
        } catch (RuntimeException ignored) {
            // 后台启动受限时静默，下次打开 App 再拉起
        }
    }

    static void stop(Context context) {
        try {
            context.stopService(new Intent(context, AutoSignService.class));
        } catch (RuntimeException ignored) {
            // 已停止
        }
    }

    @Override public void onCreate() {
        super.onCreate();
        thread = new HandlerThread("auto-sign");
        thread.start();
        handler = new Handler(thread.getLooper());
        PowerManager pm = (PowerManager) getSystemService(POWER_SERVICE);
        if (pm != null) {
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Hyacinthus:autoSign");
            wakeLock.setReferenceCounted(false);
        }
        createChannel();
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        YktLogin.Session session = YktLogin.load(this);
        if (session == null || !SignPrefs.auto(this, session.userId())
                || !SignPrefs.patrol(this, session.userId())) {
            stopSelf();
            return START_NOT_STICKY;
        }
        switchUser(session.userId());
        startForeground(NOTICE_ID, notification("自动签到已开启",
                "检测到正在上课的课堂后自动以巡课入口签到"));
        if (!polling) {
            polling = true;
            if (wakeLock != null && !wakeLock.isHeld()) wakeLock.acquire();
            handler.post(tick);
        }
        return START_STICKY;
    }

    private void switchUser(String uid) {
        if (uid.equals(currentUser)) return;
        currentUser = uid;
        firstSeen.clear();
        attempted.clear();
    }

    private void pollOnce() {
        YktLogin.Session session = YktLogin.load(this);
        if (session == null) {
            stopSelf();
            return;
        }
        String uid = session.userId();
        if (!SignPrefs.auto(this, uid) || !SignPrefs.patrol(this, uid)) {
            stopSelf();
            return;
        }
        switchUser(uid);
        String site = getSharedPreferences("app", MODE_PRIVATE)
                .getString("site", "https://www.yuketang.cn");
        try {
            List<RainClassroom.Lesson> lessons =
                    RainClassroom.activeLessons(getApplicationContext(), site);
            long now = System.currentTimeMillis();
            long delayMs = SignPrefs.delay(this, uid) * 1000L;
            for (RainClassroom.Lesson lesson : lessons) {
                String key = uid + ":" + lesson.id();
                if (attempted.contains(key)) continue;
                Long first = firstSeen.get(key);
                if (first == null) {
                    first = now;
                    firstSeen.put(key, first);
                }
            }
            for (RainClassroom.Lesson lesson : lessons) {
                String key = uid + ":" + lesson.id();
                if (attempted.contains(key)) continue;
                Long first = firstSeen.get(key);
                if (first == null) continue;
                long jitter = Math.abs(lesson.id().hashCode()) % 5000L;
                if (now < first + delayMs - jitter) continue;
                attempted.add(key);
                try {
                    RainClassroom.checkInByPatrol(getApplicationContext(), site, lesson.id());
                    updateNotification("已自动签到", lesson.title());
                } catch (IOException e) {
                    String reason = e.getMessage() == null ? "网络异常" : e.getMessage();
                    updateNotification("自动签到失败", lesson.title() + "：" + reason);
                }
            }
        } catch (IOException ignored) {
            // 网络波动时下一轮再查
        }
    }

    private void createChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            NotificationManager manager = getSystemService(NotificationManager.class);
            if (manager != null && manager.getNotificationChannel(CHANNEL) == null) {
                NotificationChannel channel = new NotificationChannel(CHANNEL,
                        "自动签到", NotificationManager.IMPORTANCE_LOW);
                channel.setShowBadge(false);
                manager.createNotificationChannel(channel);
            }
        }
    }

    private Notification notification(String title, String text) {
        Intent open = new Intent(this, HomeActivity.class);
        open.setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        PendingIntent pending = PendingIntent.getActivity(this, 0, open,
                PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE);
        return new NotificationCompat.Builder(this, CHANNEL)
                .setSmallIcon(R.drawable.ic_logo)
                .setContentTitle(title)
                .setContentText(text)
                .setContentIntent(pending)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .build();
    }

    private void updateNotification(String title, String text) {
        NotificationManager manager = getSystemService(NotificationManager.class);
        if (manager != null) manager.notify(NOTICE_ID, notification(title, text));
    }

    @Override public void onDestroy() {
        polling = false;
        if (handler != null) handler.removeCallbacksAndMessages(null);
        if (wakeLock != null && wakeLock.isHeld()) wakeLock.release();
        if (thread != null) thread.quitSafely();
        super.onDestroy();
    }

    @Override public IBinder onBind(Intent intent) {
        return null;
    }
}
