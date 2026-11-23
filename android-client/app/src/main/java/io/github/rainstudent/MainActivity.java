package io.github.rainstudent;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.Intent;
import android.graphics.Bitmap;
import android.graphics.Color;
import android.graphics.Insets;
import android.net.Uri;
import android.os.Bundle;
import android.view.Gravity;
import android.view.View;
import android.view.WindowInsets;
import android.webkit.CookieManager;
import android.webkit.WebChromeClient;
import android.webkit.WebResourceRequest;
import android.webkit.WebView;
import android.webkit.WebViewClient;
import android.widget.Button;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ProgressBar;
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
    private Button pagesButton;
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
        top.setPadding(Ui.dp(this, 8), 0, Ui.dp(this, 16), 0);
        Button back = action(top, "返回", this::finish);
        back.setTextColor(ui.primary);
        TextView title = ui.title(this, "风信子 · 网页", 18);
        title.setPadding(Ui.dp(this, 8), 0, 0, 0);
        top.addView(title);
        root.addView(top, new LinearLayout.LayoutParams(-1, Ui.dp(this, 48)));

        HorizontalScrollView scroll = new HorizontalScrollView(this);
        scroll.setHorizontalScrollBarEnabled(false);
        LinearLayout bar = new LinearLayout(this);
        scroll.addView(bar);
        root.addView(scroll);
        action(bar, "选取课件图片", this::selectWebImages);
        pagesButton = action(bar, "", this::showPages);
        updatePagesButton();
        action(bar, "导入图片", this::pickImages);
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
                    .setItems(new String[]{"加入 PDF 页队列", "预览图片"}, (dialog, which) -> {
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
            notice("请先打开雨课堂课件");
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
        updatePagesButton();
        notice("已加入 " + (pages.size() - before) + " 张 · 每份最多 " + MAX_PAGES + " 页");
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
            updatePagesButton();
            notice("已加入第 " + pages.size() + " 页");
        }
    }

    private void updatePagesButton() {
        pagesButton.setText("PDF · " + pages.size());
    }

    private void showPages() {
        if (busy) return;
        if (pages.isEmpty()) {
            new AlertDialog.Builder(this).setTitle("图片转 PDF")
                    .setMessage("长按课件网页上的图片加入页队列，也可导入手机里的图片。每张图片生成一页 PDF。")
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
                .setPositiveButton("导出 PDF", (dialog, which) -> startActivityForResult(
                        new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                                .setType("application/pdf").putExtra(Intent.EXTRA_TITLE, "课堂课件.pdf"), EXPORT))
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
                    updatePagesButton();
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
