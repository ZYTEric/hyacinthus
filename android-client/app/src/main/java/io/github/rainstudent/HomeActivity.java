package io.github.rainstudent;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.graphics.Color;
import android.graphics.Insets;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Bundle;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.WindowInsets;
import android.webkit.CookieManager;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import java.io.IOException;
import java.text.SimpleDateFormat;
import java.util.ArrayList;
import java.util.Date;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Main shell: lessons, cached courseware and settings in a Material 3 style. */
public final class HomeActivity extends Activity {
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
        header.setOrientation(LinearLayout.VERTICAL);
        header.setGravity(Gravity.CENTER_VERTICAL);
        header.setPadding(Ui.dp(this, 24), 0, Ui.dp(this, 24), 0);
        TextView title = ui.title(this, "风信子", 24);
        header.addView(title);
        TextView subtitle = ui.body(this, "学生端 · 自主学习", ui.onSurfaceVariant, 13);
        header.addView(subtitle);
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
        about.addView(ui.body(this, "风信子 1.0.1\n开源学习项目，仅用于本人授权账号。",
                ui.onSurfaceVariant, 13));
        page.addView(about);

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
        io.execute(() -> {
            try {
                List<RainClassroom.Lesson> lessons =
                        RainClassroom.activeLessons(getApplicationContext(), activeSite);
                runOnUiThread(() -> {
                    if (isFinishing() || isDestroyed() || !site.equals(activeSite)) return;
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
                runOnUiThread(() -> lessonStatus.setText(
                        e.getMessage() == null ? "课堂加载失败" : e.getMessage()));
            }
        });
    }

    private View lessonCard(RainClassroom.Lesson lesson) {
        LinearLayout card = card();
        card.addView(ui.title(this, lesson.title(), 17));
        TextView id = ui.body(this, "课堂编号 " + lesson.id(), ui.onSurfaceVariant, 12);
        id.setPadding(0, Ui.dp(this, 4), 0, Ui.dp(this, 12));
        card.addView(id);
        LinearLayout actions = new LinearLayout(this);
        actions.setGravity(Gravity.CENTER_VERTICAL);
        actions.addView(ui.filled(this, "进入课堂", () -> enterLesson(lesson, MODE_LESSON)));
        actions.addView(ui.tonal(this, "签到", () -> enterLesson(lesson, MODE_CHECKIN)));
        actions.addView(ui.text(this, "位置签到", () -> enterLesson(lesson, MODE_GEO)));
        actions.addView(ui.text(this, "网页", () -> openUrl(site + "/lesson/student/v3/" + lesson.id())));
        android.widget.HorizontalScrollView actionScroll = new android.widget.HorizontalScrollView(this);
        actionScroll.setHorizontalScrollBarEnabled(false);
        actionScroll.addView(actions);
        card.addView(actionScroll);
        return card;
    }

    private void enterLesson(RainClassroom.Lesson lesson, int mode) {
        if (busy) return;
        if (YktLogin.load(this) == null) {
            toast("请先在设置中扫码登录");
            showTab(2);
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
                                .setNeutralButton("打开网页", (dialog, which) -> openUrl(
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
            } catch (IOException e) {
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
            accountDetail.setText("扫码或手机号登录后可使用签到与实时课堂");
        } else {
            accountTitle.setText(session.name().isBlank() ? session.userId() : session.name());
            String school = session.school().isBlank() ? "未绑定学校" : session.school();
            int count = YktLogin.accounts(this).size();
            accountDetail.setText(school + " · " + session.userId()
                    + (count > 1 ? " · 本机 " + count + " 个账号" : ""));
        }
        nodeDetail.setText(site);
    }

    private void login() {
        QrLoginDialog.show(this, site, session -> {
            applySession("登录成功：" + displayName(session));
        });
    }

    /** Phone + SMS or phone + password login through the official app endpoint. */
    private void phoneLogin() {
        PhoneLoginDialog.show(this, site, session -> {
            applySession("登录成功：" + displayName(session));
        });
    }

    private static String displayName(YktLogin.Session session) {
        String name = session.name().isBlank() ? session.userId() : session.name();
        String tail = session.userId().length() > 6
                ? session.userId().substring(session.userId().length() - 6) : session.userId();
        return name + "（" + tail + "）";
    }

    /** Activate the stored session, refresh cookies and clear account-scoped lesson state. */
    private void applySession(String message) {
        syncCookies();
        LessonSession.clearAll();
        toast(message);
        refreshSettings();
        refreshLessons();
    }

    private void switchAccount() {
        List<YktLogin.Session> accounts = YktLogin.accounts(this);
        if (accounts.size() <= 1) {
            toast("只有一个账号，请先用扫码或手机号登录添加");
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
                        toast("已退出登录");
                        refreshSettings();
                        refreshLessons();
                    }
                }).show();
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
