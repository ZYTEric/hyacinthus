package io.github.rainstudent;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ActivityNotFoundException;
import android.content.ClipData;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.Insets;
import android.net.Uri;
import android.os.Bundle;
import android.text.InputType;
import android.util.TypedValue;
import android.view.Gravity;
import android.view.View;
import android.view.WindowInsets;
import android.webkit.CookieManager;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.EditText;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
import android.widget.ScrollView;
import android.widget.TextView;
import android.widget.Toast;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONTokener;

import java.io.IOException;
import java.util.ArrayList;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** Secondary screen: the official web page plus the image-to-PDF tools. */
public final class MainActivity extends Activity {
    private static final int IMPORT = 1;
    private static final int EXPORT = 2;
    private static final int MAX_PAGES = 80;
    private static final String DEFAULT_SITE = "https://www.yuketang.cn";
    private final ArrayList<Uri> pages = new ArrayList<>();
    private final ExecutorService io = Executors.newSingleThreadExecutor();
    private WebView web;
    private ProgressBar loading;
    private String site;
    private boolean busy;

    @Override public void onCreate(Bundle saved) {
        super.onCreate(saved);
        Ui.applyTheme(this);
        Ui ui = Ui.of(this);
        site = getSharedPreferences("app", MODE_PRIVATE).getString("site", DEFAULT_SITE);
        if (saved != null) {
            ArrayList<String> urls = saved.getStringArrayList("pages");
            if (urls != null) for (String url : urls) pages.add(Uri.parse(url));
        }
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

        LinearLayout top = new LinearLayout(this);
        top.setGravity(Gravity.CENTER_VERTICAL);
        top.setPadding(Ui.dp(this, 4), 0, Ui.dp(this, 16), 0);
        Button back = action(top, "返回", this::goBackOrFinish);
        back.setTextColor(ui.primary);
        TextView title = ui.title(this, "风信子 · 网页", 18);
        title.setPadding(Ui.dp(this, 4), 0, Ui.dp(this, 8), 0);
        title.setSingleLine(true);
        title.setEllipsize(android.text.TextUtils.TruncateAt.END);
        top.addView(title, new LinearLayout.LayoutParams(0, -2, 1));
        root.addView(top, new LinearLayout.LayoutParams(-1, Ui.dp(this, 48)));

        LinearLayout banner = new LinearLayout(this);
        banner.setOrientation(LinearLayout.HORIZONTAL);
        banner.setGravity(Gravity.CENTER_VERTICAL);
        banner.setPadding(Ui.dp(this, 8), Ui.dp(this, 2), Ui.dp(this, 8), Ui.dp(this, 6));
        int bannerTextSize = getResources().getConfiguration().screenWidthDp >= 600 ? 14 : 12;
        bannerAction(banner, "查看或编辑URL", this::showUrlDialog, bannerTextSize);
        bannerAction(banner, "在外部浏览器中打开", this::openInExternalBrowser, bannerTextSize);
        bannerAction(banner, "导出为PDF", this::showPdfTools, bannerTextSize);
        root.addView(banner, new LinearLayout.LayoutParams(-1, Ui.dp(this, 42)));

        loading = new ProgressBar(this, null, android.R.attr.progressBarStyleHorizontal);
        root.addView(loading, new LinearLayout.LayoutParams(-1, Ui.dp(this, 3)));

        web = new WebView(this);
        web.getSettings().setJavaScriptEnabled(true);
        web.getSettings().setDomStorageEnabled(true);
        web.getSettings().setAllowFileAccess(false);
        web.getSettings().setAllowContentAccess(false);
        web.getSettings().setSupportZoom(true);
        web.getSettings().setBuiltInZoomControls(true);
        web.getSettings().setDisplayZoomControls(false);
        CookieManager.getInstance().setAcceptThirdPartyCookies(web, false);
        web.setWebViewClient(new WebViewClient() {
            @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                Uri uri = request.getUrl();
                if (SlidePdf.rainHost(uri) || isWechatLogin(uri)) return false;
                if (request.isForMainFrame()) notice("已离开雨课堂登录或课堂域名");
                return true;
            }
        });
        web.setWebChromeClient(new WebChromeClient() {
            @Override public void onProgressChanged(WebView view, int progress) {
                loading.setProgress(progress);
                loading.setVisibility(progress == 100 ? View.INVISIBLE : View.VISIBLE);
            }
        });
        web.setOnLongClickListener(view -> {
            WebView.HitTestResult hit = web.getHitTestResult();
            int type = hit.getType();
            if (type != WebView.HitTestResult.IMAGE_TYPE
                    && type != WebView.HitTestResult.SRC_IMAGE_ANCHOR_TYPE) return false;
            String address = hit.getExtra();
            if (address == null || !SlidePdf.rainHost(Uri.parse(address))) return false;
            new AlertDialog.Builder(this).setTitle("课件图片")
                    .setItems(new String[]{"加入 PDF 导出", "预览图片"}, (dialog, which) -> {
                        Uri uri = Uri.parse(address);
                        if (which == 0) addPage(uri);
                        else preview(uri);
                    }).show();
            return true;
        });
        root.addView(web, new LinearLayout.LayoutParams(-1, 0, 1));
        Bundle state = saved == null ? null : saved.getBundle("web");
        if (state == null || web.restoreState(state) == null) {
            String url = getIntent().getStringExtra("url");
            web.loadUrl(url == null ? site + "/web" : url);
        }
    }

    private boolean isWechatLogin(Uri uri) {
        String host = uri.getHost();
        return "https".equals(uri.getScheme()) && ("open.weixin.qq.com".equals(host)
                || "mp.weixin.qq.com".equals(host)) && uri.getUserInfo() == null
                && (uri.getPort() == -1 || uri.getPort() == 443);
    }

    private void selectWebImages() {
        if (busy) return;
        String page = web.getUrl();
        if (page == null || !SlidePdf.rainHost(Uri.parse(page))) {
            notice("当前不是雨课堂页面，请先打开课件");
            return;
        }
        web.evaluateJavascript("""
                (() => {
                  const slides = [];
                  for (const image of document.images) {
                    if (!image.complete || image.naturalWidth < 320 || image.naturalHeight < 180) continue;
                    const rect = image.getBoundingClientRect();
                    const style = getComputedStyle(image);
                    if (!rect.width || !rect.height || style.visibility !== 'visible') continue;
                    const source = image.currentSrc || image.src;
                    if (source && !slides.includes(source)) slides.push(source);
                    if (slides.length === 80) break;
                  }
                  return JSON.stringify(slides);
                })()
                """, value -> {
            if (isFinishing() || isDestroyed() || !page.equals(web.getUrl())) return;
            try {
                Object result = new JSONTokener(value).nextValue();
                if (!(result instanceof String json)) return;
                JSONArray images = new JSONArray(json);
                LinkedHashSet<Uri> candidates = new LinkedHashSet<>();
                for (int i = 0; i < images.length(); i++) {
                    Uri uri = Uri.parse(images.getString(i));
                    if (SlidePdf.rainHost(uri) && !pages.contains(uri)) candidates.add(uri);
                }
                showImagePicker(List.copyOf(candidates));
            } catch (JSONException e) {
                notice("无法读取当前网页图片");
            }
        });
    }

    private void showImagePicker(List<Uri> candidates) {
        if (candidates.isEmpty()) {
            notice("当前网页没有可添加的课件图。请打开课件或长按单张图片");
            return;
        }
        String[] labels = new String[candidates.size()];
        boolean[] selected = new boolean[candidates.size()];
        for (int i = 0; i < labels.length; i++) {
            String name = candidates.get(i).getLastPathSegment();
            labels[i] = "图片 " + (i + 1) + (name == null ? "" : " · " + name);
        }
        new AlertDialog.Builder(this).setTitle("选择已加载的课件图片")
                .setMultiChoiceItems(labels, selected, (dialog, i, checked) -> selected[i] = checked)
                .setNeutralButton("全部加入", (dialog, index) -> appendImages(candidates))
                .setPositiveButton("加入所选", (dialog, index) -> {
                    List<Uri> chosen = new ArrayList<>();
                    for (int i = 0; i < selected.length; i++) {
                        if (selected[i]) chosen.add(candidates.get(i));
                    }
                    appendImages(chosen);
                })
                .setNegativeButton("取消", null).show();
    }

    private void appendImages(List<Uri> images) {
        int before = pages.size();
        for (Uri image : images) {
            if (pages.size() == MAX_PAGES) break;
            if (!pages.contains(image)) pages.add(image);
        }
        notice("已加入 " + (pages.size() - before) + " 张，点击顶部“导出为PDF”生成文件");
    }

    private void pickImages() {
        Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("image/*")
                .addCategory(Intent.CATEGORY_OPENABLE).putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true);
        startActivityForResult(intent, IMPORT);
    }

    private void addPage(Uri uri) {
        if (pages.contains(uri)) {
            notice("这张图片已加入");
        } else if (pages.size() == MAX_PAGES) {
            notice("每份 PDF 最多 " + MAX_PAGES + " 页");
        } else {
            pages.add(uri);
            notice("已加入第 " + pages.size() + " 页，点击顶部“导出为PDF”生成文件");
        }
    }

    private void goBackOrFinish() {
        if (web != null && web.canGoBack()) web.goBack();
        else finish();
    }

    private void showUrlDialog() {
        String current = web == null ? null : web.getUrl();
        if (current == null || current.trim().isEmpty()) {
            current = getIntent().getStringExtra("url");
        }
        if (current == null) current = "";
        EditText input = new EditText(this);
        input.setInputType(InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        input.setText(current);
        input.setSelectAllOnFocus(false);
        input.setSelection(current.length());
        int pad = Ui.dp(this, 20);
        android.widget.FrameLayout holder = new android.widget.FrameLayout(this);
        holder.setPadding(pad, Ui.dp(this, 8), pad, 0);
        holder.addView(input, new android.widget.FrameLayout.LayoutParams(-1, -2));
        new AlertDialog.Builder(this)
                .setTitle("查看或编辑 URL")
                .setView(holder)
                .setPositiveButton("打开", (dialog, which) -> {
                    String url = input.getText().toString().trim();
                    if (url.isEmpty()) {
                        notice("请输入网址");
                        return;
                    }
                    if (!url.contains("://")) url = "https://" + url;
                    web.loadUrl(url);
                })
                .setNeutralButton("复制", (dialog, which) -> {
                    android.content.ClipboardManager clipboard =
                            (android.content.ClipboardManager) getSystemService(CLIPBOARD_SERVICE);
                    if (clipboard != null) {
                        clipboard.setPrimaryClip(ClipData.newPlainText("url",
                                input.getText().toString().trim()));
                        notice("已复制 URL");
                    }
                })
                .setNegativeButton("取消", null)
                .show();
    }

    private void openInExternalBrowser() {
        String url = web == null ? null : web.getUrl();
        if (url == null || url.trim().isEmpty()) {
            url = getIntent().getStringExtra("url");
        }
        if (url == null || url.trim().isEmpty()) {
            notice("当前没有可打开的网页");
            return;
        }
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url)));
        } catch (ActivityNotFoundException | IllegalArgumentException e) {
            notice("没有可用的外部浏览器");
        }
    }

    private Button bannerAction(LinearLayout parent, String label, Runnable command,
                                int textSizeSp) {
        Button button = new Button(this, null, android.R.attr.borderlessButtonStyle);
        button.setAllCaps(false);
        button.setMinWidth(0);
        button.setMinimumWidth(0);
        button.setPadding(0, 0, 0, 0);
        button.setTextSize(TypedValue.COMPLEX_UNIT_SP, textSizeSp);
        button.setTextColor(Ui.of(this).primary);
        button.setText(label);
        button.setOnClickListener(view -> command.run());
        parent.addView(button, new LinearLayout.LayoutParams(0, -1, 1));
        return button;
    }

    /** 一个入口讲清楚 PDF 导出能做什么：批量选网页图片、相册导入、查看队列、导出。 */
    private void showPdfTools() {
        if (busy) return;
        Ui ui = Ui.of(this);
        LinearLayout panel = new LinearLayout(this);
        panel.setOrientation(LinearLayout.VERTICAL);
        int pad = Ui.dp(this, 22);
        panel.setPadding(pad, Ui.dp(this, 4), pad, 0);
        TextView intro = ui.body(this, pages.isEmpty()
                ? "可从当前网页批量选图、从相册导入，或长按网页图片加入，整理好后一键导出 PDF。"
                : "已选 " + pages.size() + " 页，可继续添加图片或直接导出。",
                ui.onSurfaceVariant, 14);
        panel.addView(intro);

        ScrollView scroller = new ScrollView(this);
        scroller.setFillViewport(true);
        scroller.addView(panel);
        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle("导出 PDF")
                .setView(scroller)
                .setNegativeButton("关闭", null)
                .create();

        Runnable pickWebAction = () -> {
            dialog.dismiss();
            selectWebImages();
        };
        Button pickWeb = pages.isEmpty()
                ? ui.filled(this, "选取当前网页图片", pickWebAction)
                : ui.tonal(this, "选取当前网页图片", pickWebAction);

        Button importBtn = ui.tonal(this, "从相册导入图片", () -> {
            dialog.dismiss();
            pickImages();
        });

        Button queueBtn = ui.text(this, pages.isEmpty()
                ? "查看页队列（暂无图片）" : "查看页队列（" + pages.size() + " 页）", () -> {
            dialog.dismiss();
            showPages();
        });
        queueBtn.setEnabled(!pages.isEmpty());

        Runnable exportAction = () -> {
            dialog.dismiss();
            createPdfDocument();
        };
        String exportLabel = pages.isEmpty() ? "导出 PDF" : "导出 PDF（" + pages.size() + " 页）";
        Button exportBtn = pages.isEmpty()
                ? ui.tonal(this, exportLabel, exportAction)
                : ui.filled(this, exportLabel, exportAction);
        exportBtn.setEnabled(!pages.isEmpty());

        // 横屏手机高度很矮，四项竖排会被裁掉，改为两行两列；竖屏仍用清晰的大按钮。
        boolean compact = getResources().getConfiguration().screenHeightDp < 480;
        if (compact) {
            panel.addView(toolPair(pickWeb, importBtn), toolRow(Ui.dp(this, 12)));
            LinearLayout.LayoutParams secondRow = toolRow(Ui.dp(this, 8));
            secondRow.bottomMargin = Ui.dp(this, 4);
            panel.addView(toolPair(queueBtn, exportBtn), secondRow);
        } else {
            panel.addView(pickWeb, toolRow(Ui.dp(this, 14)));
            panel.addView(importBtn, toolRow(Ui.dp(this, 8)));
            LinearLayout.LayoutParams queueRow = toolRow(Ui.dp(this, 4));
            panel.addView(queueBtn, queueRow);
            LinearLayout.LayoutParams exportRow = toolRow(Ui.dp(this, 4));
            exportRow.bottomMargin = Ui.dp(this, 4);
            panel.addView(exportBtn, exportRow);
        }
        dialog.show();
    }

    private LinearLayout toolPair(View left, View right) {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setGravity(Gravity.CENTER_VERTICAL);
        row.addView(left, new LinearLayout.LayoutParams(0, -2, 1));
        android.view.View gap = new android.view.View(this);
        row.addView(gap, new LinearLayout.LayoutParams(Ui.dp(this, 8), 1));
        row.addView(right, new LinearLayout.LayoutParams(0, -2, 1));
        return row;
    }

    private LinearLayout.LayoutParams toolRow(int topMargin) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-1, -2);
        params.topMargin = topMargin;
        return params;
    }

    private void createPdfDocument() {
        if (busy) return;
        if (pages.isEmpty()) {
            notice("请先添加图片");
            return;
        }
        startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType("application/pdf")
                .putExtra(Intent.EXTRA_TITLE, "课堂课件.pdf"), EXPORT);
    }

    private void showPages() {
        if (busy) return;
        if (pages.isEmpty()) {
            new AlertDialog.Builder(this).setTitle("页队列为空")
                    .setMessage("点击顶部“导出为PDF”可以批量选取当前网页图片或从相册导入；"
                            + "也可以长按网页中的单张图片加入。")
                    .setPositiveButton("导入图片", (dialog, which) -> pickImages())
                    .setNegativeButton("关闭", null).show();
            return;
        }
        String[] labels = new String[pages.size()];
        for (int i = 0; i < labels.length; i++) {
            labels[i] = "第 " + (i + 1) + " 页 · " + ("content".equals(pages.get(i).getScheme()) ? "本地图片" : "课件图片");
        }
        new AlertDialog.Builder(this).setTitle("PDF 页队列")
                .setItems(labels, (dialog, index) -> editPage(index))
                .setPositiveButton("导出 PDF", (dialog, which) -> createPdfDocument())
                .setNegativeButton("关闭", null).show();
    }

    private void editPage(int index) {
        new AlertDialog.Builder(this).setTitle("第 " + (index + 1) + " 页")
                .setItems(new String[]{"预览", "上移一页", "下移一页", "移除"}, (dialog, which) -> {
                    if (which == 0) {
                        preview(pages.get(index));
                        return;
                    }
                    if (which == 1 && index > 0) java.util.Collections.swap(pages, index, index - 1);
                    if (which == 2 && index + 1 < pages.size()) java.util.Collections.swap(pages, index, index + 1);
                    if (which == 3) pages.remove(index);
                    showPages();
                }).show();
    }

    private void preview(Uri uri) {
        if (busy) return;
        busy = true;
        io.execute(() -> {
            try {
                Bitmap bitmap = SlidePdf.load(getApplicationContext(), uri);
                runOnUiThread(() -> {
                    busy = false;
                    if (isFinishing() || isDestroyed()) {
                        bitmap.recycle();
                        return;
                    }
                    ImageView image = new ImageView(this);
                    image.setBackgroundColor(0xff101923);
                    image.setScaleType(ImageView.ScaleType.FIT_CENTER);
                    image.setImageBitmap(bitmap);
                    AlertDialog dialog = new AlertDialog.Builder(this).setView(image)
                            .setPositiveButton("关闭", null).create();
                    dialog.setOnDismissListener(ignored -> {
                        image.setImageDrawable(null);
                        bitmap.recycle();
                    });
                    dialog.show();
                    dialog.getWindow().setLayout(-1, -1);
                });
            } catch (IOException | RuntimeException e) {
                runOnUiThread(() -> finishTask("无法预览这张图片"));
            }
        });
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (result != RESULT_OK || data == null) return;
        if (request == IMPORT) {
            ClipData clip = data.getClipData();
            if (clip != null) {
                for (int i = 0; i < clip.getItemCount(); i++) importPage(clip.getItemAt(i).getUri());
            } else if (data.getData() != null) importPage(data.getData());
        } else if (request == EXPORT && data.getData() != null && !pages.isEmpty() && !busy) {
            Uri target = data.getData();
            List<Uri> snapshot = List.copyOf(pages);
            busy = true;
            notice("正在生成 " + snapshot.size() + " 页 PDF");
            io.execute(() -> {
                try {
                    SlidePdf.write(getApplicationContext(), snapshot, target);
                    runOnUiThread(() -> finishTask("PDF 已保存"));
                } catch (IOException | RuntimeException e) {
                    runOnUiThread(() -> finishTask("导出失败，请检查图片能否打开和目标文件是否可写"));
                }
            });
        }
    }

    private void importPage(Uri uri) {
        try {
            getContentResolver().takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION);
        } catch (SecurityException ignored) {
            // Some providers grant access only for the current activity.
        }
        addPage(uri);
    }

    private void finishTask(String message) {
        busy = false;
        if (!isFinishing() && !isDestroyed()) notice(message);
    }

    private void notice(String message) {
        Toast.makeText(this, message, Toast.LENGTH_SHORT).show();
    }

    private Button action(LinearLayout parent, String label, Runnable command) {
        Button button = new Button(this, null, android.R.attr.borderlessButtonStyle);
        button.setAllCaps(false);
        button.setTextColor(Ui.of(this).primary);
        button.setText(label);
        button.setOnClickListener(view -> command.run());
        parent.addView(button);
        return button;
    }

    @Override protected void onSaveInstanceState(Bundle out) {
        super.onSaveInstanceState(out);
        Bundle state = new Bundle();
        web.saveState(state);
        out.putBundle("web", state);
        ArrayList<String> urls = new ArrayList<>();
        for (Uri uri : pages) urls.add(uri.toString());
        out.putStringArrayList("pages", urls);
    }

    @Override public void onBackPressed() {
        if (web.canGoBack()) web.goBack();
        else super.onBackPressed();
    }

    @Override protected void onPause() {
        super.onPause();
        CookieManager.getInstance().flush();
    }

    @Override protected void onDestroy() {
        io.shutdown();
        web.destroy();
        super.onDestroy();
    }
}
