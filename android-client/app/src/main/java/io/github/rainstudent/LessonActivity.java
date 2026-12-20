package io.github.rainstudent;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ContentValues;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.res.Configuration;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.Insets;
import android.net.Uri;
import android.os.Bundle;
import android.os.Environment;
import android.os.Handler;
import android.os.Looper;
import android.provider.MediaStore;
import android.text.Html;
import android.text.InputType;
import android.util.Base64;
import android.util.Log;
import android.view.GestureDetector;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.Window;
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;
import android.widget.Button;
import android.widget.CheckBox;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.GridLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.RadioButton;
import android.widget.RadioGroup;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import androidx.core.content.FileProvider;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import java.io.OutputStream;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Date;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;

/** Full-screen courseware viewer with live slide tracking, in-class problems and PDF export. */
public final class LessonActivity extends Activity {
    private static final int EXPORT = 1;

    private final ExecutorService io = Executors.newFixedThreadPool(2);
    private final ExecutorService prefetch = Executors.newSingleThreadExecutor();
    private ImageView image;
    private TextView status;
    private TextView pageLabel;
    private LessonSession.Entry entry;
    private String site;
    private String lessonId;
    private int index;
    private YktSocket socket;
    private int socketGeneration;
    private volatile boolean leaving;
    private boolean reconnecting;
    /** 连续重连次数：用于指数退避，连接成功后清零。 */
    private int socketAttempts;
    private final Object loadLock = new Object();
    private String loadingId = "";
    private int coverRetriedPage = -1;
    private LinearLayout actionBar;
    private FrameLayout.LayoutParams barParams;
    private final List<View> actionItems = new ArrayList<>();
    /** 是否跟随老师当前放映的课件与页码；手动翻页或按按钮可暂停。 */
    private boolean followTeacher = true;
    private Button followButton;
    /** 暂停跟随后老师的最新位置，恢复跟随时一次性追上去。 */
    private String pendingPresentationId = "";
    private int pendingPage = -1;
    private static final long BAR_IDLE_MS = 6000L;
    private final Handler chromeHandler = new Handler(Looper.getMainLooper());
    private boolean chromeReady;
    /** 底栏与顶部状态是否显示；单击课件页可随时切换，长时间不操作也会自动隐藏。 */
    private boolean chromeVisible = true;
    private final Runnable barIdle = () -> {
        if (!chromeReady || leaving || !chromeVisible) return;
        hideChrome(true);
    };

    /** Open problems in arrival order, plus their deadlines and UI cards. */
    private final Map<String, LessonSession.Problem> openProblems = new LinkedHashMap<>();
    private final Map<String, Long> problemDeadlines = new HashMap<>();
    private final Map<String, Long> problemTimes = new HashMap<>();
    private final Set<String> answeredProblems = new HashSet<>();
    private final Set<String> closedProblems = new HashSet<>();
    private final Map<String, CardBinding> cards = new HashMap<>();
    private final Handler ticker = new Handler(Looper.getMainLooper());
    private final Runnable countdownTick = this::refreshCountdowns;
    private AlertDialog problemPanel;
    private LinearLayout problemCards;
    private TextView problemTitle;
    private int problemSequence;
    private SharedPreferences problemPrefs;
    private boolean pendingProblemPanel;
    private String doneKey;

    private static final class CardBinding {
        final RadioGroup radio;
        final List<CheckBox> boxes = new ArrayList<>();
        final EditText input;
        final TextView countdown;
        final TextView status;
        final Button submit;

        CardBinding(RadioGroup radio, EditText input, TextView countdown, TextView status, Button submit) {
            this.radio = radio;
            this.input = input;
            this.countdown = countdown;
            this.status = status;
            this.submit = submit;
        }
    }

    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        Ui.applyTheme(this);
        site = getIntent().getStringExtra("site");
        lessonId = getIntent().getStringExtra("lessonId");
        entry = lessonId == null ? null : LessonSession.get(lessonId);
        boolean cachedOnly = false;
        if (entry == null && lessonId != null) {
            LessonSession.Presentation cached = LessonSession.readCached(this, lessonId);
            if (cached != null) {
                entry = new LessonSession.Entry(lessonId, "", "");
                entry.activePresentationId = cached.id();
                entry.presentation = cached;
                cachedOnly = true;
            }
        }
        if (entry == null || (site == null && !cachedOnly)) {
            Toast.makeText(this, "课堂会话已失效，请重新签到", Toast.LENGTH_SHORT).show();
            finish();
            return;
        }
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        problemPrefs = getSharedPreferences("lesson_problems", MODE_PRIVATE);
        doneKey = "done:" + lessonId;
        answeredProblems.addAll(problemPrefs.getStringSet(doneKey, Set.of()));
        buildUi();
        hideSystemBars();
        if (entry.presentation != null) {
            showPresentation(entry.presentation, -1);
            if (cachedOnly) status.setText("缓存课件 · " + entry.presentation.title());
        } else if (!entry.activePresentationId.trim().isEmpty()) {
            loadPresentation(entry.activePresentationId, -1, false);
        } else {
            status.setText("正在等待老师放映课件…");
            retryLessonInfo();
        }
        if (!cachedOnly) connectSocket();
    }

    private void retryLessonInfo() {
        submit(() -> {
            try {
                if (!RainClassroom.refreshLessonInfo(getApplicationContext(), site, entry)) return;
                String id = entry.activePresentationId;
                if (id.trim().isEmpty()) return;
                runOnUiThread(() -> {
                    if (leaving) return;
                    if (entry.presentation != null) showPresentation(entry.presentation, -1);
                    else loadPresentation(id, -1, false);
                });
            } catch (IOException | RuntimeException e) {
                Log.d("RainCheck", "lesson_info retry failed: " + e.getMessage());
            }
        });
    }

    private void buildUi() {
        FrameLayout root = new FrameLayout(this);
        boolean night = (getResources().getConfiguration().uiMode
                & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
        root.setBackgroundColor(night ? 0xff1b1d21 : Color.BLACK);

        image = new ImageView(this);
        image.setScaleType(ImageView.ScaleType.FIT_CENTER);
        root.addView(image, new FrameLayout.LayoutParams(-1, -1));

        status = new TextView(this);
        status.setTextColor(Color.WHITE);
        status.setTextSize(14);
        status.setPadding(dp(16), dp(10), dp(16), dp(10));
        status.setBackgroundColor(0x99000000);
        FrameLayout.LayoutParams top = new FrameLayout.LayoutParams(-1, -2, Gravity.TOP);
        root.addView(status, top);

        actionBar = new LinearLayout(this);
        actionBar.setOrientation(LinearLayout.VERTICAL);
        actionBar.setBackgroundColor(0x99000000);
        actionBar.setPadding(dp(4), dp(4), dp(4), dp(4));

        pageLabel = new TextView(this);
        pageLabel.setTextColor(Color.WHITE);
        pageLabel.setTextSize(14);
        pageLabel.setGravity(Gravity.CENTER);
        pageLabel.setPadding(dp(8), 0, dp(8), 0);

        actionItems.clear();
        actionItems.add(makeAction("上一页", () -> {
            pauseFollowForManual();
            showPage(index - 1);
        }));
        actionItems.add(pageLabel);
        actionItems.add(makeAction("下一页", () -> {
            pauseFollowForManual();
            showPage(index + 1);
        }));
        followButton = makeAction("暂停跟随", this::toggleFollow);
        actionItems.add(followButton);
        actionItems.add(makeAction("答题", this::showProblemPanel));
        actionItems.add(makeAction("全览", this::showOverview));
        actionItems.add(makeAction("换课", this::switchLesson));
        actionItems.add(makeAction("重连", this::rejoin));
        actionItems.add(makeAction("导出 PDF", this::chooseExport));
        actionItems.add(makeAction("关闭", this::finish));
        rebuildActionBar();
        barParams = new FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM);
        barParams.bottomMargin = dp(12);
        root.addView(actionBar, barParams);
        // 长按底栏：保存或分享当前页。
        actionBar.setOnClickListener(view -> showChrome());
        actionBar.setOnLongClickListener(view -> {
            showChrome();
            showSlideMenu();
            return true;
        });

        GestureDetector gestures = new GestureDetector(this,
                new GestureDetector.SimpleOnGestureListener() {
                    @Override public boolean onDown(MotionEvent event) {
                        return true;
                    }

                    @Override public boolean onSingleTapUp(MotionEvent event) {
                        // 单击课件页：显示时完全隐藏工具栏，隐藏时再单击恢复显示。
                        toggleChrome();
                        return true;
                    }

                    @Override public boolean onFling(MotionEvent from, MotionEvent to,
                                                     float velocityX, float velocityY) {
                        if (from == null || to == null) return false;
                        float dx = to.getX() - from.getX();
                        float dy = to.getY() - from.getY();
                        if (Math.abs(dx) < dp(72) || Math.abs(dx) < Math.abs(dy) * 1.5f) {
                            return false;
                        }
                        showChrome();
                        pauseFollowForManual();
                        // 左滑看上一页，右划看下一页。
                        showPage(dx < 0 ? index - 1 : index + 1);
                        return true;
                    }
                });
        root.setClickable(true);
        root.setOnTouchListener((view, event) -> {
            gestures.onTouchEvent(event);
            return false;
        });

        // Keep text and controls out of punch-hole cameras and dynamic islands.
        root.setOnApplyWindowInsetsListener((view, inset) -> {
            Insets cut = inset.getInsets(WindowInsets.Type.displayCutout());
            status.setPadding(dp(16) + cut.left, dp(10) + cut.top, dp(16) + cut.right, dp(10));
            barParams.leftMargin = cut.left;
            barParams.rightMargin = cut.right;
            barParams.bottomMargin = dp(12) + cut.bottom;
            actionBar.setLayoutParams(barParams);
            return inset;
        });
        root.requestApplyInsets();

        setContentView(root);
        chromeReady = true;
        showChrome();
    }

    /** Phones wrap the controls into two rows; tablets and landscape use a single row. */
    private void rebuildActionBar() {
        if (actionBar == null) return;
        for (View item : actionItems) {
            if (item.getParent() instanceof android.view.ViewGroup parent) {
                parent.removeView(item);
            }
        }
        actionBar.removeAllViews();
        int columns = getResources().getConfiguration().screenWidthDp >= 600
                ? actionItems.size() : 5;
        for (int start = 0; start < actionItems.size(); start += columns) {
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.CENTER);
            int end = Math.min(start + columns, actionItems.size());
            for (int i = start; i < end; i++) {
                View item = actionItems.get(i);
                item.setOnLongClickListener(v -> {
                    showChrome();
                    showSlideMenu();
                    return true;
                });
                row.addView(item, new LinearLayout.LayoutParams(0, dp(44), 1));
            }
            actionBar.addView(row, new LinearLayout.LayoutParams(-1, dp(44)));
        }
    }

    private Button makeAction(String label, Runnable command) {
        Button button = new Button(this, null, android.R.attr.borderlessButtonStyle);
        button.setAllCaps(false);
        button.setTextColor(Color.WHITE);
        button.setText(label);
        button.setTextSize(13);
        button.setPadding(0, 0, 0, 0);
        button.setMinHeight(0);
        button.setMinimumHeight(0);
        button.setMinWidth(0);
        button.setMinimumWidth(0);
        button.setOnClickListener(view -> {
            showChrome();
            command.run();
        });
        return button;
    }

    /** 同时显示顶部状态和底部按钮，并重新开始空闲计时。 */
    private void showChrome() {
        if (!chromeReady) return;
        boolean wasHidden = !chromeVisible
                || actionBar.getVisibility() != View.VISIBLE
                || status.getVisibility() != View.VISIBLE;
        chromeVisible = true;
        chromeHandler.removeCallbacks(barIdle);
        chromeHandler.postDelayed(barIdle, BAR_IDLE_MS);
        actionBar.animate().cancel();
        status.animate().cancel();
        actionBar.setVisibility(View.VISIBLE);
        status.setVisibility(View.VISIBLE);
        if (wasHidden) {
            actionBar.setAlpha(0f);
            status.setAlpha(0f);
            actionBar.animate().alpha(1f).setDuration(200).start();
            status.animate().alpha(1f).setDuration(200).start();
        } else {
            actionBar.setAlpha(1f);
            status.setAlpha(1f);
        }
    }

    /** 完全隐藏顶部状态和底部按钮；淡化结束后设为 GONE，避免透明按钮仍可点击。 */
    private void hideChrome(boolean animate) {
        if (!chromeReady) return;
        chromeVisible = false;
        chromeHandler.removeCallbacks(barIdle);
        actionBar.animate().cancel();
        status.animate().cancel();
        if (!animate) {
            actionBar.setAlpha(0f);
            actionBar.setVisibility(View.GONE);
            status.setAlpha(0f);
            status.setVisibility(View.GONE);
            return;
        }
        actionBar.animate().alpha(0f).setDuration(250).withEndAction(() -> {
            if (!chromeVisible && !leaving && actionBar != null) {
                actionBar.setVisibility(View.GONE);
            }
        }).start();
        status.animate().alpha(0f).setDuration(250).withEndAction(() -> {
            if (!chromeVisible && !leaving && status != null) {
                status.setVisibility(View.GONE);
            }
        }).start();
    }

    private void toggleChrome() {
        if (chromeVisible) hideChrome(true);
        else showChrome();
    }

    /** 手动翻页即视为不再跟老师，避免老师下一次翻页把用户拽走。 */
    private void pauseFollowForManual() {
        if (!followTeacher) return;
        followTeacher = false;
        if (followButton != null) followButton.setText("跟随");
    }

    private void toggleFollow() {
        followTeacher = !followTeacher;
        if (followButton != null) followButton.setText(followTeacher ? "暂停跟随" : "跟随");
        if (followTeacher) {
            resumeTeacherPresentation();
            Toast.makeText(this, "已恢复跟随教师课件", Toast.LENGTH_SHORT).show();
        } else {
            Toast.makeText(this, "已暂停跟随，可自行翻页", Toast.LENGTH_SHORT).show();
        }
    }

    /** 恢复跟随时直接跳到老师当前所在的课件和页码。 */
    private void resumeTeacherPresentation() {
        String pres = pendingPresentationId;
        int page = pendingPage;
        pendingPresentationId = "";
        pendingPage = -1;
        if (!pres.trim().isEmpty()
                && (entry.presentation == null || !pres.equals(entry.presentation.id()))) {
            loadPresentation(pres, page, false);
        } else if (page > 0) {
            showPage(page - 1);
        }
    }

    /** 长按底栏：保存或分享当前页。 */
    private void showSlideMenu() {
        LessonSession.Slide slide = currentSlide();
        if (slide == null) {
            Toast.makeText(this, "还没有可用的课件页", Toast.LENGTH_SHORT).show();
            return;
        }
        new AlertDialog.Builder(this)
                .setTitle("第 " + (index + 1) + " 页")
                .setItems(new String[]{"保存到相册", "调用分享"}, (dialog, which) -> {
                    if (which == 0) saveCurrentPage();
                    else shareCurrentPage();
                })
                .setNegativeButton("取消", null)
                .show();
    }

    private LessonSession.Slide currentSlide() {
        LessonSession.Presentation presentation = entry == null ? null : entry.presentation;
        if (presentation == null || presentation.slides().isEmpty()) return null;
        int clamped = Math.max(0, Math.min(index, presentation.slides().size() - 1));
        return presentation.slides().get(clamped);
    }

    private void saveCurrentPage() {
        LessonSession.Slide slide = currentSlide();
        if (slide == null) {
            Toast.makeText(this, "还没有可用的课件页", Toast.LENGTH_SHORT).show();
            return;
        }
        final int page = index + 1;
        status.setText("正在保存第 " + page + " 页…");
        submit(() -> {
            Bitmap bitmap = null;
            try {
                bitmap = SlidePdf.load(getApplicationContext(), Uri.parse(slide.coverUrl()));
                saveToGallery(bitmap, page);
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    Toast.makeText(this, "已保存到相册/风信子", Toast.LENGTH_SHORT).show();
                    status.setText("第 " + page + " 页已保存到相册");
                });
            } catch (IOException | RuntimeException e) {
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    String message = e.getMessage() == null ? "请重试" : e.getMessage();
                    Toast.makeText(this, "保存失败：" + message, Toast.LENGTH_LONG).show();
                    status.setText("保存失败：" + message);
                });
            } finally {
                if (bitmap != null) bitmap.recycle();
            }
        });
    }

    private void saveToGallery(Bitmap bitmap, int page) throws IOException {
        ContentValues values = new ContentValues();
        String stamp = new SimpleDateFormat("yyyyMMdd-HHmmss", Locale.CHINA).format(new Date());
        values.put(MediaStore.Images.Media.DISPLAY_NAME, "风信子-" + stamp + "-P" + page + ".jpg");
        values.put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg");
        values.put(MediaStore.Images.Media.RELATIVE_PATH,
                Environment.DIRECTORY_PICTURES + "/风信子");
        values.put(MediaStore.Images.Media.IS_PENDING, 1);
        Uri target = getContentResolver().insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values);
        if (target == null) throw new IOException("无法创建相册图片");
        try (OutputStream out = getContentResolver().openOutputStream(target)) {
            if (out == null || !bitmap.compress(Bitmap.CompressFormat.JPEG, 92, out)) {
                throw new IOException("写入图片失败");
            }
        } catch (IOException e) {
            getContentResolver().delete(target, null, null);
            throw e;
        }
        values.clear();
        values.put(MediaStore.Images.Media.IS_PENDING, 0);
        getContentResolver().update(target, values, null, null);
    }

    private void shareCurrentPage() {
        LessonSession.Slide slide = currentSlide();
        if (slide == null) {
            Toast.makeText(this, "还没有可用的课件页", Toast.LENGTH_SHORT).show();
            return;
        }
        final int page = index + 1;
        status.setText("正在准备分享第 " + page + " 页…");
        submit(() -> {
            Bitmap bitmap = null;
            try {
                bitmap = SlidePdf.load(getApplicationContext(), Uri.parse(slide.coverUrl()));
                File dir = new File(getCacheDir(), "share");
                if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException("无法创建分享缓存");
                File file = new File(dir, "hyacinthus-" + lessonId + "-p" + page + ".jpg");
                try (OutputStream out = new FileOutputStream(file)) {
                    if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 92, out)) {
                        throw new IOException("写入图片失败");
                    }
                }
                Uri uri = FileProvider.getUriForFile(this, getPackageName() + ".files", file);
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    Intent send = new Intent(Intent.ACTION_SEND)
                            .setType("image/jpeg")
                            .putExtra(Intent.EXTRA_STREAM, uri)
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION);
                    startActivity(Intent.createChooser(send, "分享课件页"));
                    status.setText("第 " + page + " 页已准备分享");
                });
            } catch (IOException | RuntimeException e) {
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    String message = e.getMessage() == null ? "请重试" : e.getMessage();
                    Toast.makeText(this, "分享失败：" + message, Toast.LENGTH_LONG).show();
                    status.setText("分享失败：" + message);
                });
            } finally {
                if (bitmap != null) bitmap.recycle();
            }
        });
    }

    private void hideSystemBars() {
        WindowInsetsController controller = getWindow().getInsetsController();
        if (controller != null) {
            controller.hide(WindowInsets.Type.systemBars());
            controller.setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
        }
    }

    private void connectSocket() {
        YktLogin.Session session = YktLogin.load(this);
        String uid = session == null ? "" : session.userId();
        String cookie = session == null ? "" : session.cookie();
        final int generation = ++socketGeneration;
        YktSocket created = new YktSocket(site, lessonId, uid, entry.lessonToken, cookie, new YktSocket.Listener() {
            @Override public void onOpen() {
                if (generation != socketGeneration) return;
                reconnecting = false;
                socketAttempts = 0;
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    if (entry.presentation == null) status.setText("已连接课堂，等待课件…");
                });
            }

            @Override public void onEvent(JSONObject event) {
                if (generation != socketGeneration || leaving) return;
                handleEvent(event);
            }

            @Override public void onClosed(String reason) {
                if (generation != socketGeneration) return;
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    status.setText("实时连接已断开，正在重连…");
                    scheduleReconnect();
                });
            }
        });
        socket = created;
        created.connect();
    }

    private void scheduleReconnect() {
        if (reconnecting || leaving) return;
        reconnecting = true;
        socketAttempts = Math.min(socketAttempts + 1, 5);
        // 3s → 6s → 12s → 24s → 30s，并叠加 0~1s 抖动，避免断网恢复时全体同时重连。
        long delay = Math.min(30000L, 3000L << (socketAttempts - 1));
        delay += (long) (Math.random() * 1000);
        final long pause = delay;
        new Thread(() -> {
            try {
                Thread.sleep(pause);
            } catch (InterruptedException e) {
                return;
            }
            runOnUiThread(() -> {
                reconnecting = false;
                if (leaving || isFinishing() || isDestroyed()) return;
                connectSocket();
            });
        }, "ykt-ws-retry").start();
    }

    private void rejoin() {
        if (leaving) return;
        status.setText("正在重新连接课堂…");
        submit(() -> {
            try {
                RainClassroom.refreshTokens(getApplicationContext(), site, entry);
                try {
                    RainClassroom.refreshLessonInfo(getApplicationContext(), site, entry);
                } catch (IOException e) {
                    Log.d("RainCheck", "rejoin lesson_info failed: " + e.getMessage());
                }
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    if (entry.presentation != null) showPresentation(entry.presentation, -1);
                    socketGeneration++;
                    if (socket != null) socket.close();
                    connectSocket();
                });
            } catch (IOException | RuntimeException e) {
                runOnUiThread(() -> status.setText("重连失败："
                        + (e.getMessage() == null ? "请稍后重试" : e.getMessage())));
            }
        });
    }

    /** Pick another ongoing lesson when the teacher forgot to end the previous one. */
    private void switchLesson() {
        if (leaving) return;
        status.setText("正在查询其他课堂…");
        submit(() -> {
            try {
                List<RainClassroom.Lesson> lessons =
                        RainClassroom.activeLessons(getApplicationContext(), site);
                List<RainClassroom.Lesson> others = new ArrayList<>();
                for (RainClassroom.Lesson lesson : lessons) {
                    if (!lesson.id().equals(lessonId)) others.add(lesson);
                }
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    if (others.isEmpty()) {
                        status.setText("当前没有其他正在进行的课堂");
                        Toast.makeText(this, "当前没有其他正在进行的课堂", Toast.LENGTH_SHORT).show();
                        return;
                    }
                    String[] titles = new String[others.size()];
                    for (int i = 0; i < others.size(); i++) titles[i] = others.get(i).title();
                    new AlertDialog.Builder(this)
                            .setTitle("选择要进入的课堂")
                            .setItems(titles, (dialog, which) -> switchTo(others.get(which)))
                            .setNegativeButton("取消", null)
                            .show();
                });
            } catch (IOException | RuntimeException e) {
                runOnUiThread(() -> status.setText("课堂列表加载失败："
                        + (e.getMessage() == null ? "请重试" : e.getMessage())));
            }
        });
    }

    private void switchTo(RainClassroom.Lesson lesson) {
        status.setText("正在进入「" + lesson.title() + "」…");
        submit(() -> {
            try {
                LessonSession.Entry next = RainClassroom.enterLesson(
                        getApplicationContext(), site, lesson);
                if (next == null) throw new IOException("无法进入课堂");
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    Intent intent = new Intent(this, LessonActivity.class);
                    intent.putExtra("site", site);
                    intent.putExtra("lessonId", lesson.id());
                    startActivity(intent);
                    finish();
                });
            } catch (IOException | RuntimeException e) {
                runOnUiThread(() -> status.setText("切换课堂失败："
                        + (e.getMessage() == null ? "请重试" : e.getMessage())));
            }
        });
    }

    private void handleEvent(JSONObject event) {
        String op = event.optString("op");
        Log.d("RainWs", "op=" + op);
        switch (op) {
            case "hello" -> handleHello(event);
            case "slidenav" -> handleSlideEvent(event);
            case "showpresentation" -> {
                String pres = event.optString("presentation", presentationId(event));
                // Seed the timeline so late joiners see problems already published in this lesson.
                parseTimeline(event.optJSONArray("timeline"), pres, null);
                if (!pres.trim().isEmpty()) {
                    if (shouldFollowTeacher()) loadPresentation(pres, pageOf(event), false);
                    else rememberTeacherPosition(pres, pageOf(event));
                }
            }
            case "presentationupdated", "presentationcreated" -> {
                String pres = event.optString("presentation", presentationId(event));
                if (!pres.trim().isEmpty()) {
                    if (shouldFollowTeacher()) loadPresentation(pres, -1, true);
                    else rememberTeacherPosition(pres, -1);
                }
            }
            case "slide", "slideupdated", "presentationon", "slideshow" -> handleSlideEvent(event);
            case "unlockproblem", "problem" -> handleProblemEvent(event);
            case "probleminfo" -> updateProblemDeadline(event);
            case "extendtime" -> extendProblem(event);
            case "problemfinished" -> finishProblem(event.optString("prob",
                    event.optString("problemid", "")));
            case "problemremark" -> finishProblem(event.optJSONObject("remark") == null ? ""
                    : event.optJSONObject("remark").optString("prob", ""));
            case "showfinished", "presentationoff", "presentationstop" ->
                    runOnUiThread(() -> status.setText("老师已结束课件放映"));
            case "lessonfinished" -> {
                runOnUiThread(() -> status.setText("课堂已结束"));
                if (!BuildConfig.STANDALONE) {
                    YktLogin.Session session = YktLogin.load(this);
                    String endedLesson = lessonId;
                    if (session != null && endedLesson != null) {
                        io.execute(() -> {
                            try {
                                Cloud.reportLessonEnd(getApplicationContext(),
                                        session.userId(), endedLesson);
                            } catch (IOException ignored) {
                                // 离线时由服务端定时回收
                            }
                        });
                    }
                }
            }
            default -> {
            }
        }
    }

    private void handleHello(JSONObject event) {
        String message = event.optString("message", "");
        if (!message.trim().isEmpty()) {
            Log.d("RainWs", "hello rejected: " + message);
            runOnUiThread(() -> status.setText("课堂连接鉴权失败，请点底部「重连」"));
            return;
        }
        Set<String> unlocked = null;
        JSONArray rows = event.optJSONArray("unlockedproblem");
        if (rows != null) {
            unlocked = new HashSet<>();
            for (int i = 0; i < rows.length(); i++) {
                String id = rows.optString(i, "");
                if (!id.trim().isEmpty()) unlocked.add(id);
            }
        }
        String pres = event.optString("presentation", "");
        parseTimeline(event.optJSONArray("timeline"), pres, unlocked);
        if (!pres.trim().isEmpty()) {
            loadPresentation(pres, pageOf(event), false);
        } else if (entry.presentation == null) {
            runOnUiThread(() -> status.setText("已连接课堂，等待老师放映课件…"));
        }
    }

    /** Read the timeline carried by hello/showpresentation so late joiners see the current state. */
    private void parseTimeline(JSONArray timeline, String presOverride, Set<String> unlocked) {
        if (timeline == null) return;
        String pres = presOverride == null ? "" : presOverride;
        int page = -1;
        boolean hasOpen = false;
        long now = System.currentTimeMillis();
        for (int i = 0; i < timeline.length(); i++) {
            JSONObject item = timeline.optJSONObject(i);
            if (item == null) continue;
            String type = item.optString("type");
            if ("slide".equals(type)) {
                if (pres.trim().isEmpty()) pres = item.optString("pres", "");
                int si = item.optInt("si", -1);
                if (si > 0) page = si;
            } else if ("problem".equals(type)) {
                String id = item.optString("prob", item.optString("problemid", ""));
                if (id.trim().isEmpty() || answeredProblems.contains(id)) continue;
                LessonSession.Problem problem = findProblem(id);
                if (problem == null) continue;
                long dt = item.optLong("dt", 0);
                int limit = item.optInt("limit", -1);
                boolean open = (unlocked != null && unlocked.contains(id))
                        || (limit > 0 && (millisOf(dt) > 0 ? millisOf(dt) : now) + limit * 1000L > now);
                // Historical problems are added as cards but never auto-pop the panel.
                addProblem(problem, limit, dt, false);
                if (open) hasOpen = true;
            }
        }
        if (!pres.trim().isEmpty()) {
            if (shouldFollowTeacher()) loadPresentation(pres, page, false);
            else rememberTeacherPosition(pres, page);
        }
        if (hasOpen) {
            runOnUiThread(() -> {
                if (!openProblems.isEmpty()
                        && (problemPanel == null || !problemPanel.isShowing())) {
                    showProblemPanel();
                }
            });
        }
    }

    private void handleSlideEvent(JSONObject event) {
        JSONObject slide = event.optJSONObject("slide");
        String pres = presentationId(event);
        int page = pageOf(event);
        int slideIndex = event.optInt("slideindex", event.optInt("index", -1));
        if (slide != null) {
            if (pres.trim().isEmpty()) {
                pres = slide.optString("pres", slide.optString("presentation",
                        slide.optString("presentationid")));
            }
            if (page < 0) page = slide.optInt("si", slide.optInt("page", -1));
            if (slideIndex < 0) slideIndex = slide.optInt("index", slide.optInt("slideindex", -1));
        }
        if (page < 0 && slideIndex >= 0) page = slideIndex + 1;
        if (!shouldFollowTeacher()) {
            rememberTeacherPosition(pres, page);
            if (page > 0) status.setText("老师在第 " + page + " 页 · 已暂停跟随");
            return;
        }
        String active = entry.presentation == null ? entry.activePresentationId : entry.presentation.id();
        if (!pres.trim().isEmpty() && !pres.equals(active)) {
            loadPresentation(pres, page, false);
        } else if (page > 0) {
            showPage(page - 1);
        }
    }

    private static int pageOf(JSONObject event) {
        int page = event.optInt("si", event.optInt("page", -1));
        if (page < 0) page = event.optInt("slideindex", event.optInt("index", -1));
        return page;
    }

    /** 暂停跟随后，首次进入仍需加载课件，否则暂停的用户会一直黑屏。 */
    private boolean shouldFollowTeacher() {
        return followTeacher || entry.presentation == null;
    }

    private void rememberTeacherPosition(String pres, int page) {
        if (pres != null && !pres.trim().isEmpty()) pendingPresentationId = pres;
        if (page > 0) pendingPage = page;
    }

    private static String presentationId(JSONObject event) {
        String pres = event.optString("presentation", event.optString("presentationid", ""));
        return pres == null ? "" : pres;
    }

    private void loadPresentation(String presentationId, int page, boolean force) {
        if (leaving || presentationId == null || presentationId.trim().isEmpty()) return;
        synchronized (loadLock) {
            if (!force && presentationId.equals(loadingId)) return;
            if (!force && entry.presentation != null && presentationId.equals(entry.presentation.id())) {
                if (page > 0) showPage(page - 1);
                return;
            }
            loadingId = presentationId;
        }
        runOnUiThread(() -> {
            if (!leaving && !isFinishing() && !isDestroyed()) status.setText("正在加载课件…");
        });
        submit(() -> {
            try {
                LessonSession.Presentation presentation =
                        RainClassroom.fetchPresentation(getApplicationContext(), site, entry, presentationId);
                entry.activePresentationId = presentationId;
                entry.presentation = presentation;
                LessonSession.savePresentation(getApplicationContext(), entry);
                // Cache every page so flipping and the overview are instant on weak networks.
                prefetchCovers(presentation);
                runOnUiThread(() -> {
                    if (leaving) return;
                    showPresentation(presentation, page);
                });
            } catch (IOException e) {
                LessonSession.Presentation cached = LessonSession.readCached(getApplicationContext(), lessonId);
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    if (cached != null) {
                        entry.activePresentationId = cached.id();
                        entry.presentation = cached;
                        showPresentation(cached, -1);
                        status.setText("网络课件加载失败，已显示本地缓存");
                    } else {
                        status.setText(e.getMessage() == null ? "课件加载失败" : e.getMessage());
                    }
                });
            } finally {
                synchronized (loadLock) {
                    if (presentationId.equals(loadingId)) loadingId = "";
                }
            }
        });
    }

    private void showPresentation(LessonSession.Presentation presentation, int page) {
        runOnUiThread(() -> {
            if (leaving || isFinishing() || isDestroyed()) return;
            List<LessonSession.Slide> slides = presentation.slides();
            if (slides.isEmpty()) {
                status.setText("课件没有可用页面");
                return;
            }
            // Also seeds problems for late joiners and for entries made before the deck is shown.
            seedPresentationProblems(presentation);
            status.setText(presentation.title() + " · 共 " + slides.size() + " 页");
            showPageNow(page > 0 ? page - 1 : 0);
        });
    }

    private void prefetchCovers(LessonSession.Presentation presentation) {
        try {
            prefetch.execute(() -> {
                for (LessonSession.Slide slide : presentation.slides()) {
                    if (leaving) return;
                    try {
                        Bitmap bitmap = SlidePdf.load(getApplicationContext(),
                                Uri.parse(slide.coverUrl()));
                        bitmap.recycle();
                    } catch (IOException | RuntimeException ignored) {
                    }
                }
                // 预取写入后再按 TTL / 容量清理，避免刚缓存的页面被立即裁掉。
                SlidePdf.prune(getApplicationContext());
            });
        } catch (RejectedExecutionException ignored) {
        }
    }

    /** Grid of every page so the whole deck can be previewed and jumped into. */
    private void showOverview() {
        runOnUiThread(() -> {
            if (leaving || isFinishing() || isDestroyed()) return;
            final LessonSession.Presentation presentation = entry.presentation;
            if (presentation == null || presentation.slides().isEmpty()) {
                Toast.makeText(this, "还没有加载课件", Toast.LENGTH_SHORT).show();
                return;
            }
            Ui ui = Ui.of(this);
            ScrollView scroll = new ScrollView(this);
            GridLayout grid = new GridLayout(this);
            grid.setColumnCount(3);
            grid.setPadding(dp(6), dp(6), dp(6), dp(6));
            scroll.addView(grid);
            AlertDialog dialog = new AlertDialog.Builder(this)
                    .setTitle("课件全览")
                    .setView(scroll)
                    .setNegativeButton("关闭", null)
                    .create();
            dialog.show();
            Window window = dialog.getWindow();
            if (window != null) {
                window.setLayout((int) (getResources().getDisplayMetrics().widthPixels * 0.96f),
                        (int) (getResources().getDisplayMetrics().heightPixels * 0.82f));
            }
            int count = presentation.slides().size();
            for (int i = 0; i < count; i++) {
                final int page = i;
                LinearLayout cell = new LinearLayout(this);
                cell.setOrientation(LinearLayout.VERTICAL);
                cell.setPadding(dp(4), dp(4), dp(4), dp(4));
                ImageView thumb = new ImageView(this);
                thumb.setScaleType(ImageView.ScaleType.FIT_CENTER);
                thumb.setBackgroundColor(0xff222222);
                cell.addView(thumb, new LinearLayout.LayoutParams(-1, dp(96)));
                TextView label = ui.body(this, "第 " + (i + 1) + " 页", ui.onSurfaceVariant, 12);
                label.setGravity(Gravity.CENTER);
                cell.addView(label, new LinearLayout.LayoutParams(-1, -2));
                cell.setOnClickListener(view -> {
                    dialog.dismiss();
                    pauseFollowForManual();
                    showPage(page);
                });
                GridLayout.LayoutParams params = new GridLayout.LayoutParams();
                params.width = 0;
                params.columnSpec = GridLayout.spec(GridLayout.UNDEFINED, 1f);
                params.setMargins(dp(4), dp(4), dp(4), dp(4));
                grid.addView(cell, params);

                String cover = presentation.slides().get(i).coverUrl();
                submit(() -> {
                    try {
                        Bitmap bitmap = SlidePdf.load(getApplicationContext(), Uri.parse(cover));
                        runOnUiThread(() -> {
                            if (dialog.isShowing()) thumb.setImageBitmap(bitmap);
                            else bitmap.recycle();
                        });
                    } catch (IOException | RuntimeException ignored) {
                    }
                });
            }
        });
    }

    private void showPage(int target) {
        runOnUiThread(() -> showPageNow(target));
    }

    private void showPageNow(int target) {
        if (leaving || isFinishing() || isDestroyed()) return;
        LessonSession.Presentation presentation = entry.presentation;
        if (presentation == null || presentation.slides().isEmpty()) return;
        int clamped = Math.max(0, Math.min(target, presentation.slides().size() - 1));
        index = clamped;
        pageLabel.setText((clamped + 1) + " / " + presentation.slides().size());
        String cover = presentation.slides().get(clamped).coverUrl();
        submit(() -> {
            try {
                Bitmap bitmap = SlidePdf.load(getApplicationContext(), Uri.parse(cover));
                runOnUiThread(() -> {
                    if (isFinishing() || isDestroyed() || index != clamped) {
                        bitmap.recycle();
                        return;
                    }
                    image.setImageBitmap(bitmap);
                });
            } catch (IOException | RuntimeException e) {
                boolean retry = coverRetriedPage != clamped;
                if (retry) coverRetriedPage = clamped;
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    if (retry) {
                        // CDN cover URLs expire; refresh the presentation once and retry the page.
                        LessonSession.Presentation presentation2 = entry.presentation;
                        if (presentation2 != null) {
                            loadPresentation(presentation2.id(), clamped + 1, true);
                        }
                    } else {
                        status.setText("课件图片加载失败：" + (e.getMessage() == null ? "" : e.getMessage()));
                    }
                });
            }
        });
    }

    // ---------- In-class problems ----------

    private void handleProblemEvent(JSONObject event) {
        JSONObject node = event.optJSONObject("problem");
        if (node == null) node = event;
        String id = node.optString("prob", node.optString("problemid",
                node.optString("problemID", node.optString("problemId", ""))));
        if (id.trim().isEmpty()) return;
        long dt = node.optLong("dt", node.optLong("Dt", 0));
        int limit = node.optInt("limit", -1);
        if (dt > 0) problemTimes.put(id, secondsOf(dt));
        LessonSession.Problem problem = findProblem(id);
        if (problem == null) {
            runOnUiThread(() -> status.setText("收到新题目，正在获取题干…"));
            submit(() -> {
                try {
                    RainClassroom.refreshLessonInfo(getApplicationContext(), site, entry);
                } catch (IOException e) {
                    Log.d("RainCheck", "problem refresh failed: " + e.getMessage());
                }
                if (findProblem(id) == null) {
                    String pres = entry.presentation != null
                            ? entry.presentation.id() : entry.activePresentationId;
                    if (!pres.trim().isEmpty()) {
                        try {
                            entry.presentation = RainClassroom.fetchPresentation(
                                    getApplicationContext(), site, entry, pres);
                            LessonSession.savePresentation(getApplicationContext(), entry);
                        } catch (IOException e) {
                            Log.d("RainCheck", "problem presentation refetch failed: " + e.getMessage());
                        }
                    }
                }
                runOnUiThread(() -> {
                    if (leaving) return;
                    LessonSession.Problem found = findProblem(id);
                    if (found == null) {
                        Toast.makeText(this, "收到题目但未取到题干，请点「重连」后重试",
                                Toast.LENGTH_LONG).show();
                    } else {
                        reopenProblem(id);
                        addProblem(found, limit, dt, true);
                    }
                });
            });
            return;
        }
        reopenProblem(id);
        addProblem(problem, limit, dt, true);
    }

    private void updateProblemDeadline(JSONObject event) {
        String id = event.optString("problemid", event.optString("prob", ""));
        if (id.trim().isEmpty()) return;
        int limit = event.optInt("limit", -1);
        long now = event.optLong("now", System.currentTimeMillis());
        long dt = event.optLong("dt", 0);
        if (limit <= 0) {
            markProblemClosed(id);
            return;
        }
        long remaining = limit * 1000L - Math.max(0, now - (dt > 0 ? dt : now));
        problemDeadlines.put(id, System.currentTimeMillis() + Math.max(0, remaining));
        reopenProblem(id);
    }

    private void extendProblem(JSONObject event) {
        JSONObject node = event.optJSONObject("problem");
        if (node == null) node = event;
        String id = node.optString("problemid", node.optString("prob",
                node.optString("problemId", "")));
        if (id.trim().isEmpty()) return;
        int limit = node.optInt("limit", -1);
        long dt = millisOf(node.optLong("dt", 0));
        if (limit <= 0) {
            problemDeadlines.remove(id);
        } else {
            problemDeadlines.put(id, (dt > 0 ? dt : System.currentTimeMillis()) + limit * 1000L);
        }
        // A collected problem becomes answerable again once the teacher adds time.
        reopenProblem(id);
        if (!openProblems.containsKey(id) && !answeredProblems.contains(id)) {
            LessonSession.Problem problem = findProblem(id);
            if (problem != null) addProblem(problem, limit, dt, false);
        }
    }

    /** Persist answered ids so re-entering or reconnecting never re-opens submitted problems. */
    private void markAnswered(String problemId) {
        if (problemId == null || problemId.trim().isEmpty()) return;
        answeredProblems.add(problemId);
        if (problemPrefs == null || doneKey == null) return;
        Set<String> saved = new HashSet<>(problemPrefs.getStringSet(doneKey, Set.of()));
        saved.add(problemId);
        problemPrefs.edit().putStringSet(doneKey, saved).apply();
    }

    private void addProblem(LessonSession.Problem problem, int limit, long dt, boolean open) {
        if (problem == null || problem.id().trim().isEmpty()
                || answeredProblems.contains(problem.id())) {
            return;
        }
        if (dt > 0) problemTimes.put(problem.id(), secondsOf(dt));
        openProblems.put(problem.id(), problem);
        if (limit > 0) {
            problemDeadlines.put(problem.id(),
                    (millisOf(dt) > 0 ? millisOf(dt) : System.currentTimeMillis()) + limit * 1000L);
        }
        runOnUiThread(() -> {
            if (leaving || isFinishing() || isDestroyed()) return;
            if (problemPanel != null && problemPanel.isShowing()) {
                appendProblemCard(problem);
                refreshCountdowns();
            } else if (open) {
                showProblemPanel();
            }
        });
    }

    private LessonSession.Problem findProblem(String id) {
        LessonSession.Presentation presentation = entry == null ? null : entry.presentation;
        if (presentation == null || id == null || id.trim().isEmpty()) return null;
        for (LessonSession.Slide slide : presentation.slides()) {
            LessonSession.Problem problem = slide.problem();
            if (problem != null && id.equals(problem.id())) return problem;
        }
        return null;
    }

    /**
     * Add every problem embedded in the courseware, including ones pushed before this device
     * joined and ones the teacher has not opened yet, so「答题」always lists the whole lesson.
     */
    private void seedPresentationProblems(LessonSession.Presentation presentation) {
        if (presentation == null) return;
        for (LessonSession.Slide slide : presentation.slides()) {
            LessonSession.Problem problem = slide.problem();
            if (problem == null) continue;
            addProblem(problem, -1, problem.dt(), false);
        }
        runOnUiThread(() -> {
            if (!pendingProblemPanel || openProblems.isEmpty() || leaving) return;
            pendingProblemPanel = false;
            showProblemPanel();
        });
    }

    /**
     * The teacher can extend a problem after collecting it. Re-open the card so students who
     * missed the original window can still answer late.
     */
    private void reopenProblem(String id) {
        if (id == null || id.trim().isEmpty() || !closedProblems.remove(id)) return;
        runOnUiThread(() -> {
            if (leaving || isFinishing() || isDestroyed()) return;
            CardBinding binding = cards.get(id);
            if (binding == null) {
                LessonSession.Problem problem = findProblem(id);
                if (problem != null) addProblem(problem, -1, problem.dt(), false);
                return;
            }
            if (answeredProblems.contains(id)) return;
            binding.status.setText("老师已延长作答时间，可继续补答");
            binding.submit.setEnabled(true);
            enableAnswerInputs(binding);
            refreshCountdowns();
        });
    }

    private static void enableAnswerInputs(CardBinding binding) {
        if (binding.radio != null) {
            for (int i = 0; i < binding.radio.getChildCount(); i++) {
                binding.radio.getChildAt(i).setEnabled(true);
            }
        }
        for (CheckBox box : binding.boxes) box.setEnabled(true);
        if (binding.input != null) binding.input.setEnabled(true);
    }

    /** Server timestamps arrive in milliseconds; answer requests expect seconds. */
    private static long secondsOf(long dt) {
        return dt > 10_000_000_000L ? dt / 1000 : dt;
    }

    private static long millisOf(long dt) {
        if (dt <= 0) return 0;
        return dt > 10_000_000_000L ? dt : dt * 1000;
    }

    private void showProblemPanel() {
        runOnUiThread(() -> {
            if (leaving || isFinishing() || isDestroyed()) return;
            if (openProblems.isEmpty()) {
                pendingProblemPanel = true;
                Toast.makeText(this, "正在获取课堂题目…", Toast.LENGTH_SHORT).show();
                retryLessonInfo();
                return;
            }
            if (problemPanel != null && problemPanel.isShowing()) {
                refreshCountdowns();
                return;
            }
            Ui ui = Ui.of(this);
            LinearLayout root = new LinearLayout(this);
            root.setOrientation(LinearLayout.VERTICAL);
            root.setBackgroundColor(ui.surface);

            problemTitle = ui.title(this, "课堂题目 · 共 " + openProblems.size() + " 题", 18);
            problemTitle.setPadding(dp(20), dp(16), dp(20), dp(8));
            root.addView(problemTitle);

            ScrollView scroll = new ScrollView(this);
            problemCards = new LinearLayout(this);
            problemCards.setOrientation(LinearLayout.VERTICAL);
            problemCards.setPadding(dp(16), 0, dp(16), dp(16));
            scroll.addView(problemCards);
            root.addView(scroll, new LinearLayout.LayoutParams(-1, 0, 1));

            problemPanel = new AlertDialog.Builder(this)
                    .setView(root)
                    .setNegativeButton("收起", null)
                    .create();
            problemPanel.setOnDismissListener(d -> ticker.removeCallbacks(countdownTick));
            problemPanel.show();
            Window window = problemPanel.getWindow();
            if (window != null) {
                int width = (int) (getResources().getDisplayMetrics().widthPixels * 0.94f);
                window.setLayout(width, (int) (getResources().getDisplayMetrics().heightPixels * 0.72f));
            }
            cards.clear();
            problemSequence = 0;
            for (LessonSession.Problem problem : openProblems.values()) appendProblemCard(problem);
            ticker.removeCallbacks(countdownTick);
            ticker.post(countdownTick);
        });
    }

    private void appendProblemCard(LessonSession.Problem problem) {
        if (problemCards == null || cards.containsKey(problem.id())) return;
        Ui ui = Ui.of(this);
        int number = ++problemSequence;

        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(dp(16), dp(14), dp(16), dp(14));
        card.setBackground(ui.outlined(ui.surface, ui.outline, 18, this));
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-1, -2);
        params.bottomMargin = dp(12);
        card.setLayoutParams(params);

        LinearLayout header = new LinearLayout(this);
        header.setGravity(Gravity.CENTER_VERTICAL);
        TextView heading = ui.title(this, "第 " + number + " 题 · " + problem.typeName(), 15);
        header.addView(heading, new LinearLayout.LayoutParams(0, -2, 1));
        TextView countdown = ui.body(this, "不限时", ui.onSurfaceVariant, 13);
        countdown.setGravity(Gravity.END);
        header.addView(countdown);
        card.addView(header);

        if (!problem.coverUrl().trim().isEmpty()) {
            ImageView cover = new ImageView(this);
            cover.setScaleType(ImageView.ScaleType.FIT_CENTER);
            boolean imageOnly = problem.body().trim().isEmpty() || !hasOptionText(problem);
            int height = dp(imageOnly ? 220 : 140);
            card.addView(cover, new LinearLayout.LayoutParams(-1, height));
            String url = problem.coverUrl();
            submit(() -> {
                try {
                    Bitmap bitmap = SlidePdf.load(getApplicationContext(), Uri.parse(url));
                    runOnUiThread(() -> {
                        if (leaving || isFinishing() || isDestroyed()) {
                            bitmap.recycle();
                            return;
                        }
                        cover.setImageBitmap(bitmap);
                        cover.setOnClickListener(view -> showFullImage(bitmap));
                    });
                } catch (IOException | RuntimeException e) {
                    Log.d("RainCheck", "problem image failed: " + e.getMessage());
                }
            });
        }

        if (!problem.body().trim().isEmpty()) {
            TextView body = ui.body(this, plainText(problem.body(), 8000), ui.onSurface, 15);
            body.setPadding(0, dp(8), 0, dp(6));
            card.addView(body);
        }

        RadioGroup radio = new RadioGroup(this);
        EditText input = new EditText(this);
        List<CheckBox> boxes = new ArrayList<>();
        if (problem.isText()) {
            input.setHint(problem.type() == 5 ? "输入你的作答" : "输入答案");
            input.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE);
            input.setTextColor(ui.onSurface);
            card.addView(input);
        } else if (problem.options().isEmpty()) {
            appendImageOptions(problem, card, radio, boxes, ui);
        } else if (problem.isMultiple()) {
            for (LessonSession.Option option : problem.options()) {
                CheckBox box = new CheckBox(this);
                box.setText(optionText(option));
                box.setTag(option.label());
                box.setTextColor(ui.onSurface);
                boxes.add(box);
                card.addView(box);
            }
        } else {
            for (LessonSession.Option option : problem.options()) {
                RadioButton button = new RadioButton(this);
                button.setText(optionText(option));
                button.setTag(option.label());
                button.setTextColor(ui.onSurface);
                radio.addView(button);
            }
            card.addView(radio);
        }

        LinearLayout footer = new LinearLayout(this);
        footer.setGravity(Gravity.CENTER_VERTICAL);
        footer.setPadding(0, dp(8), 0, 0);
        TextView state = ui.body(this, "", ui.onSurfaceVariant, 13);
        footer.addView(state, new LinearLayout.LayoutParams(0, -2, 1));
        Button submit = ui.filled(this, "提交", () -> {
        });
        footer.addView(submit);
        card.addView(footer);

        CardBinding binding = new CardBinding(radio, input, countdown, state, submit);
        binding.boxes.addAll(boxes);
        cards.put(problem.id(), binding);
        if (!BuildConfig.STANDALONE) {
            Button ai = ui.text(this, "AI辅助", () -> askAi(problem, binding));
            footer.addView(ai, footer.getChildCount() - 1);
        }
        submit.setOnClickListener(view -> submitCard(problem, binding));
        problemCards.addView(card);
        if (problemTitle != null) {
            problemTitle.setText("课堂题目 · 共 " + openProblems.size() + " 题");
        }
        refreshCountdowns();
    }

    private static boolean hasOptionText(LessonSession.Problem problem) {
        for (LessonSession.Option option : problem.options()) {
            if (option.text() != null && !option.text().trim().isEmpty()) return true;
        }
        return false;
    }

    /** 选项印在题干图片里时，接口不会有选项文本；补一组字母供选择与提交。 */
    private void appendImageOptions(LessonSession.Problem problem, LinearLayout card,
                                    RadioGroup radio, List<CheckBox> boxes, Ui ui) {
        TextView hint = ui.body(this, "选项在图片中，请按图片选择对应字母",
                ui.onSurfaceVariant, 13);
        hint.setPadding(0, dp(4), 0, dp(4));
        card.addView(hint);
        String[] labels = {"A", "B", "C", "D"};
        if (problem.isMultiple()) {
            for (String label : labels) {
                CheckBox box = new CheckBox(this);
                box.setText(label);
                box.setTag(label);
                box.setTextColor(ui.onSurface);
                boxes.add(box);
                card.addView(box);
            }
        } else {
            for (String label : labels) {
                RadioButton button = new RadioButton(this);
                button.setText(label);
                button.setTag(label);
                button.setTextColor(ui.onSurface);
                radio.addView(button);
            }
            card.addView(radio);
        }
    }

    private static String optionText(LessonSession.Option option) {
        String text = option.text();
        if (text == null || text.trim().isEmpty()) return option.label();
        return option.label() + ". " + plainText(text, 500);
    }

    /** Convert rich text to plain text; malformed or extreme HTML must never crash the viewer. */
    private static String plainText(String html, int limit) {
        if (html == null || html.trim().isEmpty()) return "";
        String value = html.length() > limit ? html.substring(0, limit) : html;
        try {
            return Html.fromHtml(value, Html.FROM_HTML_MODE_LEGACY).toString();
        } catch (Throwable error) {
            return value;
        }
    }

    /** 用云端 AI 给出推荐答案并回填到卡片；结果仅供参考。 */
    private void askAi(LessonSession.Problem problem, CardBinding binding) {
        YktLogin.Session session = YktLogin.load(this);
        if (session == null || !Cloud.consentAgreed(this, session.userId())
                || !Cloud.registered(this, session.userId())) {
            Toast.makeText(this, "请先在设置开启云端共享", Toast.LENGTH_SHORT).show();
            return;
        }
        binding.status.setText("AI 正在作答…");
        submit(() -> {
            try {
                List<String> options = new ArrayList<>();
                for (LessonSession.Option option : problem.options()) {
                    options.add(option.text() == null ? "" : plainText(option.text(), 300));
                }
                String question = plainText(problem.body(), 4000);
                String image = "";
                // 题干为空，或选择题的选项只印在图片里时，直接把整页图片交给搜题酱。
                boolean imageQuestion = question.trim().isEmpty()
                        || (!problem.isText() && options.isEmpty());
                if (imageQuestion && !problem.coverUrl().trim().isEmpty()) {
                    Bitmap bitmap = SlidePdf.load(getApplicationContext(),
                            Uri.parse(problem.coverUrl()));
                    try {
                        image = toDataUrl(bitmap);
                    } finally {
                        bitmap.recycle();
                    }
                }
                Cloud.Answer answer = Cloud.answer(getApplicationContext(), session.userId(),
                        question, options, problem.typeName(), image, lessonId);
                runOnUiThread(() -> applyAiAnswer(problem, binding, answer));
            } catch (IOException | RuntimeException e) {
                String message = e.getMessage() == null ? "AI 请求失败" : e.getMessage();
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    binding.status.setText(message);
                });
            }
        });
    }

    private void applyAiAnswer(LessonSession.Problem problem, CardBinding binding, Cloud.Answer answer) {
        if (leaving || isFinishing() || isDestroyed()) return;
        String choice = answer.choice() == null ? "" : answer.choice().trim().toUpperCase(Locale.ROOT);
        List<String> picks = new ArrayList<>();
        if (!choice.isEmpty()) picks.add(choice);
        for (String alt : answer.alternatives()) {
            if (alt != null && !alt.trim().isEmpty()) picks.add(alt.trim().toUpperCase(Locale.ROOT));
        }
        for (String pick : picks) selectOption(problem, binding, pick, pick.equals(choice));
        if (problem.isText() && answer.text() != null && !answer.text().trim().isEmpty()) {
            binding.input.setText(answer.text().trim());
        }
        binding.status.setText(choice.isEmpty() ? "AI 已填入答案" : "AI 推荐 " + choice);
        String message = answer.explain() == null || answer.explain().trim().isEmpty()
                ? "AI 没有返回解析。" : answer.explain();
        new AlertDialog.Builder(this).setTitle("AI 辅助 · 仅供参考")
                .setMessage(message)
                .setPositiveButton("知道了", null)
                .show();
    }

    private void selectOption(LessonSession.Problem problem, CardBinding binding,
                              String label, boolean recommended) {
        if (problem.isMultiple()) {
            for (CheckBox box : binding.boxes) {
                if (!label.equals(box.getTag())) continue;
                box.setChecked(true);
                if (recommended && !box.getText().toString().contains("（AI推荐）")) {
                    box.setText(box.getText() + "（AI推荐）");
                }
            }
            return;
        }
        if (binding.radio == null) return;
        for (int i = 0; i < binding.radio.getChildCount(); i++) {
            View child = binding.radio.getChildAt(i);
            if (!(child instanceof RadioButton) || !label.equals(child.getTag())) continue;
            RadioButton button = (RadioButton) child;
            button.setChecked(true);
            if (recommended && !button.getText().toString().contains("（AI推荐）")) {
                button.setText(button.getText() + "（AI推荐）");
            }
        }
    }

    /** 搜题酱整图上传：限制边长与体积，保证请求体不超过云端 1 MB 限制。 */
    private static String toDataUrl(Bitmap source) {
        int edge = 1280;
        float scale = Math.min(1f,
                edge / (float) Math.max(source.getWidth(), source.getHeight()));
        Bitmap prepared = scale < 1f
                ? Bitmap.createScaledBitmap(source,
                        Math.max(1, Math.round(source.getWidth() * scale)),
                        Math.max(1, Math.round(source.getHeight() * scale)), true)
                : source;
        try {
            ByteArrayOutputStream out = new ByteArrayOutputStream();
            int quality = 75;
            prepared.compress(Bitmap.CompressFormat.JPEG, quality, out);
            while (out.size() > 512 * 1024 && quality > 40) {
                out.reset();
                quality -= 10;
                prepared.compress(Bitmap.CompressFormat.JPEG, quality, out);
            }
            return "data:image/jpeg;base64,"
                    + Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP);
        } finally {
            if (prepared != source) prepared.recycle();
        }
    }

    private void submitCard(LessonSession.Problem problem, CardBinding binding) {
        List<String> labels = new ArrayList<>();
        final String text = problem.isText() ? binding.input.getText().toString().trim() : "";
        if (!problem.isText() && problem.isMultiple()) {
            for (CheckBox box : binding.boxes) {
                if (box.isChecked()) labels.add((String) box.getTag());
            }
        } else if (!problem.isText()) {
            int checked = binding.radio.getCheckedRadioButtonId();
            for (int i = 0; i < binding.radio.getChildCount(); i++) {
                View child = binding.radio.getChildAt(i);
                if (child.getId() == checked) {
                    labels.add((String) child.getTag());
                    break;
                }
            }
        }
        if (labels.isEmpty() && text.trim().isEmpty()) {
            Toast.makeText(this, "请先作答", Toast.LENGTH_SHORT).show();
            return;
        }
        binding.submit.setEnabled(false);
        binding.status.setText("正在提交…");
        submit(() -> {
            try {
                long dt = problem.dt() > 0 ? problem.dt()
                        : problemTimes.getOrDefault(problem.id(), 0L);
                RainClassroom.AnswerResult answer = RainClassroom.answerProblem(
                        getApplicationContext(), site, entry, problem.id(), problem.type(),
                        labels, text, dt);
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    binding.status.setText(answer.message());
                    if (answer.code() == 0) {
                        markAnswered(problem.id());
                        markCardDone(binding, "已提交");
                    } else if (answer.code() == 50028) {
                        markAnswered(problem.id());
                        markCardDone(binding, "已在其他端作答");
                    } else if (answer.code() == 50026) {
                        // 老师收题后仍应保留补答入口；补交通道暂时失败时允许继续重试。
                        closedProblems.add(problem.id());
                        problemDeadlines.remove(problem.id());
                        binding.status.setText("已收题 · 补交未成功，可重试");
                        binding.submit.setEnabled(true);
                        refreshCountdowns();
                    } else {
                        binding.submit.setEnabled(true);
                    }
                });
            } catch (IOException | RuntimeException e) {
                runOnUiThread(() -> {
                    if (leaving || isFinishing() || isDestroyed()) return;
                    binding.status.setText(e.getMessage() == null ? "提交失败，请重试" : e.getMessage());
                    binding.submit.setEnabled(true);
                });
            }
        });
    }

    private static void markCardDone(CardBinding binding, String message) {
        binding.status.setText(message);
        binding.submit.setEnabled(false);
        if (binding.radio != null) {
            for (int i = 0; i < binding.radio.getChildCount(); i++) {
                binding.radio.getChildAt(i).setEnabled(false);
            }
        }
        for (CheckBox box : binding.boxes) box.setEnabled(false);
        if (binding.input != null) binding.input.setEnabled(false);
    }

    /** 老师收题但课堂仍在进行：保留卡片与提交按钮，提交时自动走官方补交通道。 */
    private void markProblemClosed(String id) {
        if (id == null || id.trim().isEmpty()) return;
        String problemId = id.trim();
        runOnUiThread(() -> {
            if (leaving || isFinishing() || isDestroyed()) return;
            closedProblems.add(problemId);
            problemDeadlines.remove(problemId);
            CardBinding binding = cards.get(problemId);
            if (binding != null && !answeredProblems.contains(problemId)) {
                binding.status.setText("老师已收题 · 可补答");
                binding.submit.setEnabled(true);
                enableAnswerInputs(binding);
            }
            refreshCountdowns();
        });
    }

    private void finishProblem(String id) {
        if (id == null) id = "";
        if (id.trim().isEmpty()) return;
        markProblemClosed(id.trim());
    }

    private void refreshCountdowns() {
        if (problemPanel == null || !problemPanel.isShowing() || leaving) return;
        long now = System.currentTimeMillis();
        Ui ui = Ui.of(this);
        for (Map.Entry<String, CardBinding> item : cards.entrySet()) {
            CardBinding binding = item.getValue();
            if (closedProblems.contains(item.getKey())) {
                binding.countdown.setText("已收题 · 可补答");
                binding.countdown.setTextColor(0xffc0392b);
                continue;
            }
            Long deadline = problemDeadlines.get(item.getKey());
            if (deadline == null) {
                binding.countdown.setText("不限时");
                binding.countdown.setTextColor(ui.onSurfaceVariant);
            } else {
                long left = deadline - now;
                if (left <= 0) {
                    binding.countdown.setText("已超时 · 可补答");
                    binding.countdown.setTextColor(0xffc0392b);
                } else {
                    long seconds = (left + 999) / 1000;
                    binding.countdown.setText(String.format(Locale.CHINA,
                            "剩余 %d:%02d", seconds / 60, seconds % 60));
                    binding.countdown.setTextColor(ui.primary);
                }
            }
        }
        ticker.removeCallbacks(countdownTick);
        ticker.postDelayed(countdownTick, 1000);
    }

    private void showFullImage(Bitmap bitmap) {
        ImageView view = new ImageView(this);
        view.setScaleType(ImageView.ScaleType.FIT_CENTER);
        view.setBackgroundColor(Color.BLACK);
        view.setImageBitmap(bitmap);
        AlertDialog dialog = new AlertDialog.Builder(this)
                .setView(view)
                .setNegativeButton("关闭", null)
                .create();
        dialog.show();
        Window window = dialog.getWindow();
        if (window != null) {
            window.setLayout((int) (getResources().getDisplayMetrics().widthPixels * 0.98f),
                    (int) (getResources().getDisplayMetrics().heightPixels * 0.9f));
        }
    }

    // ---------- Export ----------

    private void chooseExport() {
        LessonSession.Presentation presentation = entry.presentation;
        if (presentation == null || presentation.slides().isEmpty()) {
            Toast.makeText(this, "还没有加载课件", Toast.LENGTH_SHORT).show();
            return;
        }
        String name = presentation.title().replaceAll("[\\\\/:*?\"<>|]", "_");
        startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType("application/pdf")
                .putExtra(Intent.EXTRA_TITLE, name + ".pdf"), EXPORT);
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request != EXPORT || result != RESULT_OK || data == null || data.getData() == null) return;
        LessonSession.Presentation presentation = entry.presentation;
        if (presentation == null || presentation.slides().isEmpty()) return;
        Uri target = data.getData();
        List<Uri> pages = new ArrayList<>();
        for (LessonSession.Slide slide : presentation.slides()) pages.add(Uri.parse(slide.coverUrl()));

        ProgressBar progress = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        progress.setMax(pages.size());
        TextView label = new TextView(this);
        label.setText("正在导出 0 / " + pages.size());
        label.setPadding(dp(16), dp(8), dp(16), 0);
        LinearLayout layout = new LinearLayout(this);
        layout.setOrientation(LinearLayout.VERTICAL);
        layout.setPadding(dp(12), dp(12), dp(12), 0);
        layout.addView(label);
        layout.addView(progress);
        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle("导出课件").setView(layout).setCancelable(false).create();
        dialog.show();
        submit(() -> {
            try {
                SlidePdf.write(getApplicationContext(), pages, target, (done, total) -> runOnUiThread(() -> {
                    progress.setProgress(done);
                    label.setText("正在导出 " + done + " / " + total);
                }));
                runOnUiThread(() -> {
                    dialog.dismiss();
                    Toast.makeText(this, "课件已导出", Toast.LENGTH_SHORT).show();
                });
            } catch (IOException | RuntimeException e) {
                runOnUiThread(() -> {
                    dialog.dismiss();
                    Toast.makeText(this, "导出失败：" + (e.getMessage() == null ? "请重试" : e.getMessage()),
                            Toast.LENGTH_LONG).show();
                });
            }
        });
    }

    /** Run background work without letting a rejected or failed task kill the process. */
    private void submit(Runnable task) {
        if (leaving) return;
        try {
            io.execute(() -> {
                try {
                    task.run();
                } catch (Throwable error) {
                    Log.e("RainLesson", "background task failed", error);
                }
            });
        } catch (RejectedExecutionException ignored) {
        }
    }

    private int dp(int value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    @Override public void onBackPressed() {
        if (problemPanel != null && problemPanel.isShowing()) {
            problemPanel.dismiss();
            return;
        }
        finish();
    }

    @Override public void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        rebuildActionBar();
    }

    @Override protected void onResume() {
        super.onResume();
        hideSystemBars();
    }

    @Override protected void onDestroy() {
        leaving = true;
        socketGeneration++;
        ticker.removeCallbacks(countdownTick);
        chromeHandler.removeCallbacksAndMessages(null);
        if (problemPanel != null && problemPanel.isShowing()) problemPanel.dismiss();
        if (socket != null) socket.close();
        prefetch.shutdownNow();
        io.shutdown();
        super.onDestroy();
    }
}
