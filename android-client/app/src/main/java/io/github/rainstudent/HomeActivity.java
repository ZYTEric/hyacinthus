package io.github.rainstudent;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.Insets;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.WindowInsets;
import android.webkit.CookieManager;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import androidx.appcompat.app.AppCompatActivity;
import androidx.core.content.ContextCompat;

import com.google.android.material.dialog.MaterialAlertDialogBuilder;
import com.google.android.material.materialswitch.MaterialSwitch;

import java.io.IOException;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Date;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Main shell: lessons, cached courseware and settings in a Material 3 style. */
public final class HomeActivity extends AppCompatActivity {
    private static final String DEFAULT_SITE = "https://www.yuketang.cn";
    private static final int MODE_LESSON = 0;
    private static final int MODE_CHECKIN = 1;
    private static final int MODE_GEO = 2;

    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private Ui ui;
    private String site;
    private FrameLayout content;
    private View lessonsPage;
    private View coursewarePage;
    private View settingsPage;
    private LinearLayout lessonsList;
    private LinearLayout coursewareList;
    private TextView lessonStatus;
    private TextView coursewareStatus;
    private TextView accountTitle;
    private TextView accountDetail;
    private TextView nodeDetail;
    private final List<View> tabs = new ArrayList<>();
    private int currentTab;
    private boolean busy;
    /** 课堂列表请求序号：切号或重新刷新后，旧请求的结果一律丢弃。 */
    private int lessonsGeneration;
    /** 当前列表对应的账号，用于在点击卡片时复核。 */
    private String lessonsAccount = "";
    private QrScanDialog scanDialog;
    private RainClassroom.Lesson pendingScanLesson;
    private String pendingScanSite;
    private MaterialSwitch autoSignSwitch;
    private MaterialSwitch patrolSignSwitch;
    private TextView signDelayDetail;
    private TextView signDelayButton;
    private boolean signBinding;

    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        Ui.applyTheme(this);
        ui = Ui.of(this);
        site = getSharedPreferences("app", MODE_PRIVATE)
                .getString("site", DEFAULT_SITE);
        syncCookies();
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setBackgroundColor(ui.background);
        root.setOnApplyWindowInsetsListener((view, inset) -> {
            Insets safe = inset.getInsets(WindowInsets.Type.systemBars()
                    | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
            view.setPadding(safe.left, safe.top, safe.right, safe.bottom);
            return inset;
        });
        setContentView(root);
        root.requestApplyInsets();

        root.addView(buildHeader(), new LinearLayout.LayoutParams(-1, Ui.dp(this, 72)));

        content = new FrameLayout(this);
        root.addView(content, new LinearLayout.LayoutParams(-1, 0, 1));
        lessonsPage = buildLessonsPage();
        coursewarePage = buildCoursewarePage();
        settingsPage = buildSettingsPage();
        content.addView(lessonsPage);
        content.addView(coursewarePage);
        content.addView(settingsPage);

        root.addView(buildNavigation(), new LinearLayout.LayoutParams(-1, Ui.dp(this, 72)));
        showTab(0);
    }

    @Override protected void onResume() {
        super.onResume();
        refreshSignUi();
        AutoSignService.sync(this);
    }

    @Override protected void onPause() {
        super.onPause();
    }

    @Override public void onConfigurationChanged(Configuration newConfig) {
        super.onConfigurationChanged(newConfig);
        // 扫码过程中旋转屏幕只调整布局，不销毁扫码弹窗，避免中断正在上传的二维码与云端窗口轮询。
        if (scanDialog != null) scanDialog.onConfigurationChanged();
    }

    /** Restore the saved app session into the WebView cookie store after a process restart. */
    private void syncCookies() {
        YktLogin.Session session = YktLogin.load(this);
        if (session == null) return;
        CookieManager manager = CookieManager.getInstance();
        for (String pair : session.cookie().split("; ")) {
            if (pair.contains("=")) manager.setCookie(site, pair.trim());
        }
        manager.flush();
    }

    private View buildHeader() {
        LinearLayout header = new LinearLayout(this);
        header.setOrientation(LinearLayout.HORIZONTAL);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.setPadding(Ui.dp(this, 24), 0, Ui.dp(this, 24), 0);

        android.widget.ImageView logo = new android.widget.ImageView(this);
        logo.setImageResource(R.drawable.ic_logo);
        logo.setScaleType(android.widget.ImageView.ScaleType.FIT_CENTER);
        LinearLayout.LayoutParams logoParams =
                new LinearLayout.LayoutParams(Ui.dp(this, 44), Ui.dp(this, 44));
        logoParams.rightMargin = Ui.dp(this, 12);
        header.addView(logo, logoParams);

        LinearLayout titles = new LinearLayout(this);
        titles.setOrientation(LinearLayout.VERTICAL);
        titles.addView(ui.title(this, "风信子", 24));
        TextView subtitle = ui.body(this, "更好的雨课堂体验", ui.onSurfaceVariant, 13);
        titles.addView(subtitle);
        header.addView(titles);
        return header;
    }

    private View buildNavigation() {
        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setGravity(Gravity.CENTER);
        bar.setPadding(Ui.dp(this, 12), Ui.dp(this, 8), Ui.dp(this, 12), Ui.dp(this, 8));
        bar.setBackgroundColor(ui.surface);
        String[] labels = {"上课", "课件", "设置"};
        for (int i = 0; i < labels.length; i++) {
            final int index = i;
            TextView item = new TextView(this);
            item.setText(labels[i]);
            item.setTextSize(14);
            item.setGravity(Gravity.CENTER);
            item.setPadding(Ui.dp(this, 22), Ui.dp(this, 10), Ui.dp(this, 22), Ui.dp(this, 10));
            item.setOnClickListener(view -> showTab(index));
            LinearLayout holder = new LinearLayout(this);
            holder.setGravity(Gravity.CENTER);
            holder.addView(item);
            bar.addView(holder, new LinearLayout.LayoutParams(0, -1, 1));
            tabs.add(item);
        }
        return bar;
    }

    private void showTab(int index) {
        currentTab = index;
        lessonsPage.setVisibility(index == 0 ? View.VISIBLE : View.GONE);
        coursewarePage.setVisibility(index == 1 ? View.VISIBLE : View.GONE);
        settingsPage.setVisibility(index == 2 ? View.VISIBLE : View.GONE);
        for (int i = 0; i < tabs.size(); i++) {
            TextView item = (TextView) tabs.get(i);
            if (i == index) {
                item.setBackground(ui.rounded(ui.primaryContainer, 20, this));
                item.setTextColor(ui.onPrimaryContainer);
                item.setTypeface(android.graphics.Typeface.create("sans-serif-medium",
                        android.graphics.Typeface.NORMAL));
            } else {
                item.setBackgroundColor(Color.TRANSPARENT);
                item.setTextColor(ui.onSurfaceVariant);
                item.setTypeface(android.graphics.Typeface.create("sans-serif",
                        android.graphics.Typeface.NORMAL));
            }
        }
        if (index == 0) refreshLessons();
        else if (index == 1) refreshCourseware();
        else refreshSettings();
    }

    private View buildLessonsPage() {
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setPadding(Ui.dp(this, 20), Ui.dp(this, 8), Ui.dp(this, 20), Ui.dp(this, 24));

        LinearLayout row = new LinearLayout(this);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.addView(ui.title(this, "正在上课", 20), new LinearLayout.LayoutParams(0, -2, 1));
        row.addView(ui.text(this, "刷新", this::refreshLessons));
        page.addView(row);

        lessonStatus = ui.body(this, "正在读取登录状态…", ui.onSurfaceVariant, 13);
        lessonStatus.setPadding(0, Ui.dp(this, 4), 0, Ui.dp(this, 12));
        page.addView(lessonStatus);

        lessonsList = new LinearLayout(this);
        lessonsList.setOrientation(LinearLayout.VERTICAL);
        page.addView(lessonsList);
        scroll.addView(page);
        return scroll;
    }

    private View buildCoursewarePage() {
        ScrollView scroll = new ScrollView(this);
        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setPadding(Ui.dp(this, 20), Ui.dp(this, 8), Ui.dp(this, 20), Ui.dp(this, 24));
        page.addView(ui.title(this, "已缓存课件", 20));
        coursewareStatus = ui.body(this, "缓存保留 12 小时，最多 5 节", ui.onSurfaceVariant, 13);
        coursewareStatus.setPadding(0, Ui.dp(this, 4), 0, Ui.dp(this, 12));
        page.addView(coursewareStatus);
        coursewareList = new LinearLayout(this);
        coursewareList.setOrientation(LinearLayout.VERTICAL);
        page.addView(coursewareList);
        scroll.addView(page);
        return scroll;
    }

    private View buildSettingsPage() {
        ScrollView scroll = new ScrollView(this);
        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setPadding(Ui.dp(this, 20), Ui.dp(this, 8), Ui.dp(this, 20), Ui.dp(this, 24));

        page.addView(section("账号"));
        LinearLayout account = card();
        accountTitle = ui.title(this, "未登录", 17);
        account.addView(accountTitle);
        accountDetail = ui.body(this, "扫码登录后可使用签到与实时课堂", ui.onSurfaceVariant, 13);
        accountDetail.setPadding(0, Ui.dp(this, 4), 0, Ui.dp(this, 12));
        account.addView(accountDetail);
        LinearLayout accountActions = new LinearLayout(this);
        accountActions.setOrientation(LinearLayout.VERTICAL);
        LinearLayout accountRow1 = new LinearLayout(this);
        accountRow1.setGravity(Gravity.CENTER_VERTICAL);
        accountRow1.addView(ui.filled(this, "扫码登录", this::login));
        // Phone login is kept in the code base but hidden until the mobile captcha
        // renders correctly inside a plain WebView.
        LinearLayout accountRow2 = new LinearLayout(this);
        accountRow2.setGravity(Gravity.CENTER_VERTICAL);
        accountRow2.addView(ui.text(this, "切换账号", this::switchAccount));
        accountRow2.addView(ui.text(this, "退出登录", this::logout));
        accountActions.addView(accountRow1);
        accountActions.addView(accountRow2);
        account.addView(accountActions);
        page.addView(account);

        page.addView(section("服务器"));
        LinearLayout node = card();
        nodeDetail = ui.body(this, site, ui.onSurface, 15);
        node.addView(nodeDetail);
        LinearLayout nodeActions = new LinearLayout(this);
        nodeActions.setGravity(Gravity.CENTER_VERTICAL);
        nodeActions.setPadding(0, Ui.dp(this, 8), 0, 0);
        nodeActions.addView(ui.text(this, "切换节点", this::chooseSite));
        node.addView(nodeActions);
        page.addView(node);

        page.addView(section("课堂签到"));
        LinearLayout sign = card();
        LinearLayout autoRow = new LinearLayout(this);
        autoRow.setGravity(Gravity.CENTER_VERTICAL);
        autoRow.addView(ui.body(this, "自动签到", ui.onSurface, 15),
                new LinearLayout.LayoutParams(0, -2, 1));
        autoSignSwitch = new MaterialSwitch(this);
        autoRow.addView(autoSignSwitch);
        sign.addView(autoRow);
        TextView autoHint = ui.body(this,
                "检测到正在上课的课堂后，按设定的延迟在本机自动签到；页面挂起或退到后台也会继续执行。"
                        + "默认关闭，需同时开启巡课签到。",
                ui.onSurfaceVariant, 12);
        autoHint.setPadding(0, Ui.dp(this, 4), 0, Ui.dp(this, 8));
        sign.addView(autoHint);

        LinearLayout patrolRow = new LinearLayout(this);
        patrolRow.setGravity(Gravity.CENTER_VERTICAL);
        patrolRow.addView(ui.body(this, "巡课签到", ui.onSurface, 15),
                new LinearLayout.LayoutParams(0, -2, 1));
        patrolSignSwitch = new MaterialSwitch(this);
        patrolRow.addView(patrolSignSwitch);
        sign.addView(patrolRow);
        TextView patrolHint = ui.body(this,
                "允许用「巡课」入口签到，不需要扫码。教师端名单会标成「巡课」，"
                        + "关闭后自动签到不会执行。",
                ui.onSurfaceVariant, 12);
        patrolHint.setPadding(0, Ui.dp(this, 4), 0, Ui.dp(this, 8));
        sign.addView(patrolHint);

        signDelayDetail = ui.body(this, "", ui.onSurface, 14);
        signDelayDetail.setPadding(0, Ui.dp(this, 6), 0, 0);
        sign.addView(signDelayDetail);
        signDelayButton = ui.text(this, "设置签到延迟", this::chooseSignDelay);
        sign.addView(signDelayButton);
        page.addView(sign);

        autoSignSwitch.setOnCheckedChangeListener((button, checked) -> setAutoSign(checked));
        patrolSignSwitch.setOnCheckedChangeListener((button, checked) -> setPatrolSign(checked));

        page.addView(section("网页"));
        LinearLayout web = card();
        web.addView(ui.body(this, "官方网页仅用于查看原始页面，日常功能都在本应用内。",
                ui.onSurfaceVariant, 13));
        LinearLayout webActions = new LinearLayout(this);
        webActions.setPadding(0, Ui.dp(this, 8), 0, 0);
        webActions.addView(ui.text(this, "打开雨课堂网页", this::openWeb));
        web.addView(webActions);
        page.addView(web);

        page.addView(section("存储"));
        LinearLayout storage = card();
        storage.addView(ui.body(this, "缓存课件可离线查看和导出 PDF。", ui.onSurfaceVariant, 13));
        LinearLayout storageActions = new LinearLayout(this);
        storageActions.setPadding(0, Ui.dp(this, 8), 0, 0);
        storageActions.addView(ui.text(this, "清空课件缓存", this::clearCache));
        storage.addView(storageActions);
        page.addView(storage);

        page.addView(section("关于"));
        LinearLayout about = card();
        about.addView(ui.body(this, "风信子 " + BuildConfig.VERSION_NAME
                + "（" + BuildConfig.VERSION_CODE + "）", ui.onSurface, 14));
        about.addView(ui.body(this, "单机版（AGPL-3.0）\n"
                        + "所有数据与签到均在本机完成，不连接任何第三方服务。",
                ui.onSurfaceVariant, 12));
        about.addView(ui.body(this, "第三方组件：ZXing（Apache-2.0）、"
                        + "AndroidX / CameraX / Material Components（Apache-2.0）。\n"
                        + "图标：Rednotes Moonlight。\n"
                        + "雨课堂为学堂在线旗下产品，本项目与其无隶属关系。",
                ui.onSurfaceVariant, 12));
        page.addView(about);

        refreshSignUi();
        scroll.addView(page);
        return scroll;
    }

    private TextView section(String text) {
        TextView view = ui.title(this, text, 15);
        view.setTextColor(ui.primary);
        view.setPadding(Ui.dp(this, 4), Ui.dp(this, 18), 0, Ui.dp(this, 8));
        return view;
    }

    private LinearLayout card() {
        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(Ui.dp(this, 18), Ui.dp(this, 16), Ui.dp(this, 18), Ui.dp(this, 16));
        card.setBackground(ui.outlined(ui.surface, ui.outline, 20, this));
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-1, -2);
        params.bottomMargin = Ui.dp(this, 4);
        card.setLayoutParams(params);
        return card;
    }

    private void refreshLessons() {
        YktLogin.Session session = YktLogin.load(this);
        if (session == null) {
            lessonStatus.setText("未登录。请到「设置」扫码登录后再查看课堂。");
            lessonsList.removeAllViews();
            return;
        }
        lessonStatus.setText("正在加载课堂…");
        String activeSite = site;
        String accountKey = session.userId();
        int generation = ++lessonsGeneration;
        io.execute(() -> {
            try {
                List<RainClassroom.Lesson> lessons =
                        RainClassroom.activeLessons(getApplicationContext(), activeSite);
                runOnUiThread(() -> {
                    if (isFinishing() || isDestroyed() || !site.equals(activeSite)) return;
                    if (generation != lessonsGeneration) return;
                    YktLogin.Session current = YktLogin.load(this);
                    if (current == null || !current.userId().equals(accountKey)) return;
                    lessonsAccount = accountKey;
                    lessonsList.removeAllViews();
                    if (lessons.isEmpty()) {
                        lessonStatus.setText("当前没有正在授课的课堂");
                        return;
                    }
                    lessonStatus.setText("共 " + lessons.size() + " 节课堂");
                    for (RainClassroom.Lesson lesson : lessons) {
                        lessonsList.addView(lessonCard(lesson));
                    }
                });
            } catch (IOException e) {
                runOnUiThread(() -> {
                    if (generation != lessonsGeneration) return;
                    lessonStatus.setText(
                            e.getMessage() == null ? "课堂加载失败" : e.getMessage());
                });
            }
        });
    }

    private View lessonCard(RainClassroom.Lesson lesson) {
        LinearLayout card = card();
        LinearLayout header = new LinearLayout(this);
        header.setGravity(Gravity.TOP);
        TextView title = ui.title(this, lesson.title(), 17);
        header.addView(title, new LinearLayout.LayoutParams(0, -2, 1));
        header.addView(ui.text(this, "网页", () ->
                openUrl(site + "/lesson/student/v3/" + lesson.id())));
        card.addView(header, new LinearLayout.LayoutParams(-1, -2));
        TextView id = ui.body(this, "课堂编号 " + lesson.id(), ui.onSurfaceVariant, 12);
        id.setPadding(0, Ui.dp(this, 4), 0, Ui.dp(this, 12));
        card.addView(id);
        LinearLayout actions = new LinearLayout(this);
        actions.setGravity(Gravity.CENTER_VERTICAL);
        actions.addView(ui.filled(this, "进入课堂", () -> enterLesson(lesson, MODE_LESSON)));
        actions.addView(ui.tonal(this, "仅签到", () -> enterLesson(lesson, MODE_CHECKIN)));
        actions.addView(ui.text(this, "位置签到（实验性）", () -> enterLesson(lesson, MODE_GEO)));
        android.widget.HorizontalScrollView actionScroll = new android.widget.HorizontalScrollView(this);
        actionScroll.setHorizontalScrollBarEnabled(false);
        actionScroll.addView(actions);
        card.addView(actionScroll);
        return card;
    }

    private void enterLesson(RainClassroom.Lesson lesson, int mode) {
        if (busy) return;
        YktLogin.Session current = YktLogin.load(this);
        if (current == null) {
            toast("请先在设置中扫码登录");
            showTab(2);
            return;
        }
        if (!lessonsAccount.isEmpty() && !current.userId().equals(lessonsAccount)) {
            // 列表来自上一个账号：先刷新，避免用新账号操作旧列表里的课堂。
            toast("账号已切换，正在刷新课堂");
            refreshLessons();
            return;
        }
        busy = true;
        String activeSite = site;
        io.execute(() -> {
            try {
                LessonSession.Entry entry =
                        RainClassroom.enterLesson(getApplicationContext(), activeSite, lesson);
                runOnUiThread(() -> {
                    busy = false;
                    if (isFinishing() || isDestroyed() || !site.equals(activeSite)) return;
                    if (entry == null) return;
                    if (mode == MODE_CHECKIN) {
                        new AlertDialog.Builder(this).setTitle("签到结果")
                                .setMessage("雨课堂已接受签到请求，可以在教师名单核对考勤。")
                                .setPositiveButton("知道了", null)
                                .setNeutralButton("仍要扫描二维码", (dialog, which) ->
                                        showQrScanDialog(lesson, activeSite))
                                .setNegativeButton("打开网页", (dialog, which) -> openUrl(
                                        activeSite + "/lesson/student/v3/" + lesson.id()))
                                .show();
                    } else {
                        Intent intent = new Intent(this,
                                mode == MODE_GEO ? GeoCheckinActivity.class : LessonActivity.class);
                        intent.putExtra("site", activeSite);
                        intent.putExtra("lessonId", lesson.id());
                        startActivity(intent);
                    }
                });
            } catch (RainClassroom.DynamicQrException e) {
                runOnUiThread(() -> {
                    busy = false;
                    showQrScanDialog(lesson, activeSite);
                });
            } catch (IOException | RuntimeException e) {
                String message = e.getMessage() == null ? "操作失败" : e.getMessage();
                runOnUiThread(() -> {
                    busy = false;
                    new AlertDialog.Builder(this).setTitle("操作失败").setMessage(message)
                            .setPositiveButton("知道了", null).show();
                });
            }
        });
    }

    private void refreshCourseware() {
        List<LessonSession.CachedLesson> lessons = LessonSession.cachedLessons(this);
        coursewareList.removeAllViews();
        if (lessons.isEmpty()) {
            coursewareStatus.setText("还没有缓存课件。进入实时课堂加载一次后会自动保存。");
            return;
        }
        coursewareStatus.setText("共 " + lessons.size() + " 份，保留 12 小时");
        SimpleDateFormat format = new SimpleDateFormat("MM-dd HH:mm", Locale.CHINA);
        for (LessonSession.CachedLesson lesson : lessons) {
            LinearLayout card = card();
            card.addView(ui.title(this, lesson.title(), 17));
            String lessonId = lesson.lessonId();
            String tail = lessonId.length() > 6 ? lessonId.substring(lessonId.length() - 6) : lessonId;
            TextView detail = ui.body(this, lesson.slides() + " 页 · "
                    + format.format(new Date(lesson.saved())) + " · 课堂 " + tail,
                    ui.onSurfaceVariant, 12);
            detail.setPadding(0, Ui.dp(this, 4), 0, Ui.dp(this, 12));
            card.addView(detail);
            LinearLayout actions = new LinearLayout(this);
            actions.setGravity(Gravity.CENTER_VERTICAL);
            actions.addView(ui.filled(this, "查看", () -> {
                Intent intent = new Intent(this, LessonActivity.class);
                intent.putExtra("site", site);
                intent.putExtra("lessonId", lesson.lessonId());
                startActivity(intent);
            }));
            actions.addView(ui.text(this, "删除", () -> {
                LessonSession.removeCached(this, lesson.lessonId());
                refreshCourseware();
            }));
            card.addView(actions);
            coursewareList.addView(card);
        }
    }

    private void refreshSettings() {
        YktLogin.Session session = YktLogin.load(this);
        if (session == null) {
            accountTitle.setText("未登录");
            accountDetail.setText("扫码登录后可使用签到与实时课堂");
        } else {
            accountTitle.setText(session.name().trim().isEmpty() ? session.userId() : session.name());
            String school = session.school().trim().isEmpty() ? "未绑定学校" : session.school();
            int count = YktLogin.accounts(this).size();
            accountDetail.setText(school + " · " + session.userId()
                    + (count > 1 ? " · 本机 " + count + " 个账号" : ""));
        }
        nodeDetail.setText(site);
        refreshSignUi();
    }

    /** 两盏签到开关的联动与可用性：自动签到在本机独立运行；巡课需自动，延迟需巡课。 */
    private void refreshSignUi() {
        YktLogin.Session session = YktLogin.load(this);
        String uid = session == null ? "" : session.userId();
        boolean logged = session != null;
        boolean auto = logged && SignPrefs.auto(this, uid);
        boolean patrol = auto && SignPrefs.patrol(this, uid);
        int delay = SignPrefs.delay(this, uid);
        signBinding = true;
        if (autoSignSwitch != null) {
            autoSignSwitch.setEnabled(logged);
            autoSignSwitch.setChecked(auto);
        }
        if (patrolSignSwitch != null) {
            patrolSignSwitch.setEnabled(auto);
            patrolSignSwitch.setChecked(patrol);
        }
        if (signDelayDetail != null) {
            signDelayDetail.setText("签到延迟 " + delay + " 秒"
                    + (patrol ? "" : auto ? "（巡课签到未开启，不会执行）" : "（自动签到已关闭）"));
        }
        if (signDelayButton != null) {
            signDelayButton.setEnabled(patrol);
            signDelayButton.setAlpha(patrol ? 1f : 0.45f);
        }
        signBinding = false;
    }

    private void setAutoSign(boolean enabled) {
        if (signBinding) return;
        YktLogin.Session session = YktLogin.load(this);
        if (session == null) {
            refreshSignUi();
            return;
        }
        String uid = session.userId();
        if (enabled && !getSharedPreferences("app", MODE_PRIVATE)
                .getBoolean("autoSignAck:" + uid, false)) {
            // 首次开启先停止开关的视觉状态，等用户在弹窗里明确同意后再落地。
            refreshSignUi();
            showAutoSignRisk(uid);
            return;
        }
        applyAutoSign(uid, enabled);
    }

    private void showAutoSignRisk(String uid) {
        new MaterialAlertDialogBuilder(this)
                .setTitle("确认开启自动签到")
                .setMessage("开启后，本机检测到正在进行的课堂时，会按设定延迟以「巡课」入口自动签到。\n\n"
                        + "· 教师端考勤名单会把记录标为「巡课」，与扫码签到不同；\n"
                        + "· 自动签到可能因网络、课堂状态或风控失败，不保证成功；\n"
                        + "· 本机会保持自动签到服务运行，页面挂起、锁屏或退到后台仍会执行（通知栏会显示常驻通知）；\n"
                        + "· 每节课每个账号只尝试一次，延迟越短写入越早。\n\n"
                        + "请确认你了解并接受上述影响。")
                .setNegativeButton("取消", null)
                .setPositiveButton("同意并开启", (dialog, which) -> {
                    getSharedPreferences("app", MODE_PRIVATE).edit()
                            .putBoolean("autoSignAck:" + uid, true).apply();
                    applyAutoSign(uid, true);
                })
                .show();
    }

    private void applyAutoSign(String uid, boolean enabled) {
        SignPrefs.setAuto(this, uid, enabled);
        if (!enabled) SignPrefs.setPatrol(this, uid, false);
        refreshSignUi();
        AutoSignService.sync(this);
        if (enabled) {
            toast("已开启自动签到，延迟 " + SignPrefs.delay(this, uid) + " 秒");
        } else {
            toast("已关闭自动签到");
        }
    }

    private void setPatrolSign(boolean enabled) {
        if (signBinding) return;
        YktLogin.Session session = YktLogin.load(this);
        if (session == null) {
            refreshSignUi();
            return;
        }
        String uid = session.userId();
        if (enabled && !SignPrefs.auto(this, uid)) {
            toast("请先开启自动签到");
            refreshSignUi();
            return;
        }
        SignPrefs.setPatrol(this, uid, enabled);
        refreshSignUi();
        AutoSignService.sync(this);
        toast(enabled ? "自动签到时将使用巡课入口" : "自动签到已停用巡课入口");
    }

    private void chooseSignDelay() {
        YktLogin.Session session = YktLogin.load(this);
        if (session == null) {
            toast("请先登录");
            return;
        }
        String uid = session.userId();
        if (!SignPrefs.auto(this, uid) || !SignPrefs.patrol(this, uid)) {
            toast("请先开启自动签到与巡课签到");
            return;
        }
        int current = SignPrefs.delay(this, uid);
        String[] labels = {"25 秒（最早）", "30 秒（推荐）", "45 秒", "60 秒", "90 秒（最稳）"};
        int[] values = {25, 30, 45, 60, 90};
        int checked = 1;
        for (int i = 0; i < values.length; i++) if (values[i] == current) checked = i;
        new MaterialAlertDialogBuilder(this)
                .setTitle("签到延迟")
                .setSingleChoiceItems(labels, checked, (dialog, which) -> {
                    SignPrefs.setDelay(this, uid, values[which]);
                    refreshSignUi();
                    dialog.dismiss();
                })
                .setNegativeButton("取消", null)
                .show();
    }

    private void confirmPatrolSign(RainClassroom.Lesson lesson) {
        new MaterialAlertDialogBuilder(this)
                .setTitle("使用巡课入口签到")
                .setMessage("会以「巡课」身份写入考勤名单，教师端显示为巡课。确定现在签到吗？")
                .setNegativeButton("取消", null)
                .setPositiveButton("签到", (dialog, which) -> runPatrolSign(lesson))
                .show();
    }

    private void runPatrolSign(RainClassroom.Lesson lesson) {
        if (busy) return;
        YktLogin.Session current = YktLogin.load(this);
        if (current == null) {
            toast("请先在设置中登录");
            showTab(2);
            return;
        }
        busy = true;
        String activeSite = site;
        io.execute(() -> {
            try {
                RainClassroom.checkInByPatrol(getApplicationContext(), activeSite, lesson.id());
                runOnUiThread(() -> {
                    busy = false;
                    QrScanDialog dialog = scanDialog;
                    scanDialog = null;
                    if (dialog != null) dialog.dismiss();
                    toast("已通过巡课入口签到");
                    refreshLessons();
                    if (isFinishing() || isDestroyed()) return;
                    new MaterialAlertDialogBuilder(this)
                            .setTitle("已通过巡课入口签到")
                            .setMessage("已以「巡课」身份写入考勤名单，可进入课堂，或仍用二维码扫码签到。")
                            .setNegativeButton("仍要扫描二维码", (d, which) ->
                                    showQrScanDialog(lesson, activeSite))
                            .setPositiveButton("进入课堂", (d, which) -> {
                                if (isFinishing() || isDestroyed()) return;
                                Intent intent = new Intent(this, LessonActivity.class);
                                intent.putExtra("site", activeSite);
                                intent.putExtra("lessonId", lesson.id());
                                startActivity(intent);
                            })
                            .show();
                });
            } catch (IOException | RuntimeException e) {
                runOnUiThread(() -> {
                    busy = false;
                    toast(e.getMessage() == null ? "签到失败" : e.getMessage());
                });
            }
        });
    }

    private void login() {
        QrLoginDialog.show(this, site, session -> {
            applySession("登录成功：" + displayName(session));
        });
    }

    private static String displayName(YktLogin.Session session) {
        String name = session.name().trim().isEmpty() ? session.userId() : session.name();
        String tail = session.userId().length() > 6
                ? session.userId().substring(session.userId().length() - 6) : session.userId();
        return name + "（" + tail + "）";
    }

    /** Activate the stored session, refresh cookies and clear account-scoped lesson state. */
    private void applySession(String message) {
        syncCookies();
        LessonSession.clearAll();
        // 切号后立刻清空旧账号的课堂列表，避免界面在新账号下仍显示上一账号的数据。
        lessonsGeneration++;
        lessonsAccount = "";
        lessonsList.removeAllViews();
        lessonStatus.setText("正在加载课堂…");
        toast(message);
        refreshSettings();
        refreshLessons();
        YktLogin.Session session = YktLogin.load(this);
        if (session == null) {
            AutoSignService.stop(this);
            return;
        }
        AutoSignService.sync(this);
    }

    private void switchAccount() {
        List<YktLogin.Session> accounts = YktLogin.accounts(this);
        if (accounts.size() <= 1) {
            toast("只有一个账号，请先扫码登录添加");
            return;
        }
        YktLogin.Session active = YktLogin.load(this);
        String[] labels = new String[accounts.size()];
        for (int i = 0; i < accounts.size(); i++) {
            YktLogin.Session session = accounts.get(i);
            labels[i] = displayName(session)
                    + (active != null && session.userId().equals(active.userId()) ? " · 当前" : "");
        }
        new AlertDialog.Builder(this).setTitle("切换账号")
                .setItems(labels, (dialog, which) -> {
                    YktLogin.Session target = accounts.get(which);
                    if (active != null && target.userId().equals(active.userId())) return;
                    YktLogin.setActive(this, target.userId());
                    applySession("已切换到 " + displayName(target));
                })
                .setNegativeButton("取消", null)
                .show();
    }

    private void logout() {
        YktLogin.Session session = YktLogin.load(this);
        if (session == null) {
            toast("当前未登录");
            return;
        }
        boolean more = YktLogin.accounts(this).size() > 1;
        new AlertDialog.Builder(this).setTitle("退出当前账号")
                .setMessage(more
                        ? "退出后将自动切换到本机保存的其他账号。"
                        : "将清除本机保存的雨课堂会话，网页 Cookie 也会被清空。")
                .setNegativeButton("取消", null)
                .setPositiveButton("退出", (dialog, which) -> {
                    YktLogin.remove(this, session.userId());
                    YktLogin.Session next = YktLogin.load(this);
                    if (next != null) {
                        applySession("已切换到 " + displayName(next));
                    } else {
                        CookieManager.getInstance().removeAllCookies(null);
                        CookieManager.getInstance().flush();
                        LessonSession.clearAll();
                        AutoSignService.stop(this);
                        toast("已退出登录");
                        refreshSettings();
                        refreshLessons();
                    }
                }).show();
    }

    /** 直接在当前页弹出扫码框。 */
    private void showQrScanDialog(RainClassroom.Lesson lesson, String activeSite) {
        YktLogin.Session session = YktLogin.load(this);
        if (session == null) {
            toast("请先登录雨课堂");
            return;
        }
        if (ContextCompat.checkSelfPermission(this, android.Manifest.permission.CAMERA)
                != PackageManager.PERMISSION_GRANTED) {
            pendingScanLesson = lesson;
            pendingScanSite = activeSite;
            requestPermissions(new String[]{android.Manifest.permission.CAMERA}, 9);
            return;
        }
        openScanDialog(lesson, activeSite);
    }

    private void openScanDialog(RainClassroom.Lesson lesson, String activeSite) {
        // 上一次扫码框被关闭后引用可能还没清掉；只有仍在显示才拦截，否则视为已关闭重新弹出。
        if (scanDialog != null) {
            if (scanDialog.isShowing()) return;
            scanDialog = null;
        }
        QrScanDialog created = QrScanDialog.show(this, activeSite, lesson.id(),
                lesson.classroomId(), lessonId -> {
            scanDialog = null;
            if (lessonId == null || lessonId.trim().isEmpty()) return;
            Intent intent = new Intent(this, LessonActivity.class);
            intent.putExtra("site", activeSite);
            intent.putExtra("lessonId", lessonId);
            startActivity(intent);
        }, () -> confirmPatrolSign(lesson));
        scanDialog = created;
        created.setOnDismiss(() -> {
            if (scanDialog == created) scanDialog = null;
        });
    }

    @Override public void onRequestPermissionsResult(int requestCode, String[] permissions,
                                                    int[] results) {
        super.onRequestPermissionsResult(requestCode, permissions, results);
        if (requestCode != 9) return;
        if (results.length > 0 && results[0] == PackageManager.PERMISSION_GRANTED) {
            RainClassroom.Lesson lesson = pendingScanLesson;
            String activeSite = pendingScanSite;
            pendingScanLesson = null;
            pendingScanSite = null;
            if (lesson != null && activeSite != null) {
                openScanDialog(lesson, activeSite);
            }
        } else {
            toast("需要相机权限才能扫码");
        }
    }

    private void chooseSite() {
        EditText input = new EditText(this);
        input.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        input.setSingleLine(true);
        input.setText(site);
        new AlertDialog.Builder(this).setTitle("雨课堂节点").setView(input)
                .setNegativeButton("取消", null)
                .setPositiveButton("保存", (dialog, which) -> {
                    String value = input.getText().toString().trim();
                    Uri uri = Uri.parse(value.contains("://") ? value : "https://" + value);
                    if (!SlidePdf.rainHost(uri)) {
                        toast("请输入雨课堂官方 HTTPS 域名");
                        return;
                    }
                    site = "https://" + uri.getHost();
                    getSharedPreferences("app", MODE_PRIVATE).edit()
                            .putString("site", site).apply();
                    refreshSettings();
                    refreshLessons();
                }).show();
    }

    private void openWeb() {
        openUrl(site + "/web");
    }

    private void openUrl(String url) {
        Intent intent = new Intent(this, MainActivity.class);
        intent.putExtra("url", url);
        startActivity(intent);
    }

    private void clearCache() {
        LessonSession.clearCache(this);
        toast("课件缓存已清空");
        refreshCourseware();
    }

    private void toast(String message) {
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show();
    }

    @Override public void onBackPressed() {
        if (currentTab != 0) {
            showTab(0);
        } else {
            super.onBackPressed();
        }
    }

    @Override protected void onDestroy() {
        io.shutdownNow();
        super.onDestroy();
    }
}
