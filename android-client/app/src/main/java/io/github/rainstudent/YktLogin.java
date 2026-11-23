package io.github.rainstudent;

import android.content.Context;
import android.content.SharedPreferences;
import android.graphics.Bitmap;
import android.graphics.BitmapFactory;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.SocketTimeoutException;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * Official app-style login: QR pre-info, long-poll login and cookie collection.
 * A web session is not enough for lesson/checkin; the app login adds cookies such as sid.
 */
final class YktLogin {
    record Qr(String token, String imageUrl) {}
    record Session(String cookie, String userId, String name, String school, String server) {}
    private record Response(JSONObject json, Map<String, List<String>> headers) {}

    static final class ExpiredException extends IOException {
        ExpiredException() { super("二维码已失效，请刷新"); }
    }

    private static final String PREFS = "session";

    private YktLogin() {}

    static Session load(Context context) {
        List<Session> list = accounts(context);
        if (list.isEmpty()) return null;
        String active = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString("activeUid", "");
        for (Session session : list) {
            if (session.userId().equals(active)) return session;
        }
        return list.get(0);
    }

    /** All accounts stored on this device, most recently used first. */
    static List<Session> accounts(Context context) {
        SharedPreferences prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        List<Session> list = new ArrayList<>();
        String raw = prefs.getString("accounts", "");
        if (!raw.isBlank()) {
            try {
                JSONArray rows = new JSONArray(raw);
                for (int i = 0; i < rows.length(); i++) {
                    JSONObject row = rows.optJSONObject(i);
                    if (row == null) continue;
                    String cookie = row.optString("cookie", "");
                    String uid = row.optString("uid", "");
                    if (cookie.isBlank() || uid.isBlank()) continue;
                    list.add(new Session(cookie, uid, row.optString("name", ""),
                            row.optString("school", ""), row.optString("server", "yuketang")));
                }
            } catch (JSONException ignored) {
            }
        }
        if (list.isEmpty()) {
            // Migrate the single-account layout written by earlier versions.
            String cookie = prefs.getString("cookie", "");
            String uid = prefs.getString("uid", "");
            if (!cookie.isBlank() && !uid.isBlank()) {
                Session legacy = new Session(cookie, uid, prefs.getString("name", ""),
                        prefs.getString("school", ""), prefs.getString("server", "yuketang"));
                list.add(legacy);
                write(context, list, uid);
            }
        }
        return list;
    }

    static void setActive(Context context, String userId) {
        List<Session> list = accounts(context);
        write(context, list, userId);
    }

    static void remove(Context context, String userId) {
        List<Session> list = accounts(context);
        list.removeIf(session -> session.userId().equals(userId));
        String active = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .getString("activeUid", "");
        String next = userId.equals(active) && !list.isEmpty() ? list.get(0).userId() : active;
        write(context, list, next);
    }

    static void clear(Context context) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply();
    }

    private static void write(Context context, List<Session> list, String activeUid) {
        JSONArray rows = new JSONArray();
        Session active = null;
        for (Session session : list) {
            try {
                rows.put(new JSONObject()
                        .put("uid", session.userId())
                        .put("name", session.name())
                        .put("school", session.school())
                        .put("cookie", session.cookie())
                        .put("server", session.server()));
            } catch (JSONException ignored) {
            }
            if (session.userId().equals(activeUid)) active = session;
        }
        SharedPreferences.Editor editor = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putString("accounts", rows.toString())
                .putString("activeUid", active == null ? "" : active.userId());
        if (active == null) {
            editor.remove("cookie").remove("uid").remove("name")
                    .remove("school").remove("server");
        } else {
            editor.putString("cookie", active.cookie())
                    .putString("uid", active.userId())
                    .putString("name", active.name())
                    .putString("school", active.school())
                    .putString("server", active.server());
        }
        editor.apply();
    }

    static Qr start(String site) throws IOException {
        Response response = get(site, "/api/v3/user/login/pre-info", null);
        int code = response.json().optInt("code", -1);
        JSONObject data = response.json().optJSONObject("data");
        String token = data == null ? "" : data.optString("token");
        String image = data == null ? "" : data.optString("qrImage");
        if (code != 0 || token.isBlank() || image.isBlank()) {
            throw new IOException("无法生成登录二维码（" + code + "）");
        }
        return new Qr(token, image);
    }

    static Bitmap image(String address) throws IOException {
        HttpURLConnection connection = (HttpURLConnection) new URL(address).openConnection();
        connection.setConnectTimeout(10000);
        connection.setReadTimeout(15000);
        connection.setRequestProperty("User-Agent", "Android");
        try {
            if (connection.getResponseCode() != 200) {
                throw new IOException("二维码图片加载失败，HTTP " + connection.getResponseCode());
            }
            try (InputStream input = connection.getInputStream()) {
                Bitmap bitmap = BitmapFactory.decodeStream(input);
                if (bitmap == null) throw new IOException("二维码图片无法解析");
                return bitmap;
            }
        } finally {
            connection.disconnect();
        }
    }

    static Session poll(Context context, String site, String token, AtomicBoolean cancelled)
            throws IOException {
        while (!cancelled.get()) {
            Response response = postLogin(site, token);
            int code = response.json().optInt("code", -1);
            if (code == 0) return finish(context, site, response);
            if (code == 50400) throw new ExpiredException();
            if (code != 50001 && code != 50002 && code != 50000 && code != -1) {
                throw new IOException("登录失败（" + code + "）");
            }
            sleep(1500);
        }
        throw new IOException("已取消登录");
    }

    /** Send an SMS login code. The official endpoint requires a Tencent captcha ticket. */
    static void sendSmsCode(Context context, String site, String phone, String ticket, String rand)
            throws IOException {
        try {
            JSONObject body = new JSONObject()
                    .put("phoneNumber", phone)
                    .put("email", "")
                    .put("ticket", ticket == null ? "" : ticket)
                    .put("rand", rand == null ? "" : rand);
            Response response = postJson(site, "/api/v3/user/code/send", body, null);
            int code = response.json().optInt("code", -1);
            if (code != 0) throw new IOException(loginMessage(code, response.json()));
        } catch (JSONException e) {
            throw new IOException("无法构造验证码请求", e);
        }
    }

    static Session loginByPassword(Context context, String site, String phone, String password,
                                   String ticket, String rand) throws IOException {
        return loginApp(context, site, 1, phone, password, "", ticket, rand);
    }

    static Session loginBySms(Context context, String site, String phone, String code,
                              String ticket, String rand) throws IOException {
        return loginApp(context, site, 3, phone, "", code, ticket, rand);
    }

    /** Official app login endpoint used by gongxiaohu for phone/password and phone/SMS login. */
    private static Session loginApp(Context context, String site, int type, String phone,
                                    String password, String code, String ticket, String rand)
            throws IOException {
        try {
            JSONObject body = new JSONObject()
                    .put("type", type)
                    .put("phoneNumber", phone)
                    .put("password", password == null ? "" : password)
                    .put("email", "")
                    .put("code", code == null ? "" : code)
                    .put("pushDeviceId", deviceId(context))
                    .put("ticket", ticket == null ? "" : ticket)
                    .put("rand", rand == null ? "" : rand);
            Response response = postJson(site, "/api/v3/user/login/app", body, null);
            int result = response.json().optInt("code", -1);
            if (result != 0) throw new IOException(loginMessage(result, response.json()));
            return finish(context, site, response);
        } catch (JSONException e) {
            throw new IOException("无法构造登录请求", e);
        }
    }

    /** Stable push device id, matching the official app login payload. */
    private static String deviceId(Context context) {
        SharedPreferences prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        String id = prefs.getString("pushDeviceId", "");
        if (!id.isBlank()) return id;
        id = java.util.UUID.randomUUID().toString();
        prefs.edit().putString("pushDeviceId", id).apply();
        return id;
    }

    private static String loginMessage(int code, JSONObject json) {
        return switch (code) {
            case 50046 -> "安全验证已失效，请重新验证后再试";
            case 50001, 50002 -> "账号或密码错误";
            case 50400 -> "登录已失效，请重新验证";
            default -> {
                String message = json.optString("msg", json.optString("message", ""));
                yield message.isBlank() ? "登录失败（" + code + "）" : message;
            }
        };
    }

    private static Response postJson(String site, String path, JSONObject body, String cookie)
            throws IOException {
        HttpURLConnection connection = open(site, path);
        connection.setRequestMethod("POST");
        connection.setRequestProperty("Content-Type", "application/json");
        connection.setRequestProperty("x-client", "app");
        connection.setRequestProperty("xtbz", "ykt");
        if (cookie != null && !cookie.isBlank()) connection.setRequestProperty("Cookie", cookie);
        byte[] bytes = body.toString().getBytes(StandardCharsets.UTF_8);
        connection.setDoOutput(true);
        connection.setFixedLengthStreamingMode(bytes.length);
        try (OutputStream output = connection.getOutputStream()) {
            output.write(bytes);
        }
        return read(connection);
    }

    private static Response postLogin(String site, String token) throws IOException {
        HttpURLConnection connection = open(site, "/api/v3/user/login");
        connection.setRequestMethod("POST");
        connection.setRequestProperty("Content-Type", "application/json");
        connection.setRequestProperty("x-client", "app");
        connection.setRequestProperty("xtbz", "ykt");
        connection.setReadTimeout(45000);
        byte[] body;
        try {
            body = new JSONObject().put("token", token).toString().getBytes(StandardCharsets.UTF_8);
        } catch (JSONException e) {
            throw new IOException("无法构造登录请求", e);
        }
        connection.setDoOutput(true);
        connection.setFixedLengthStreamingMode(body.length);
        try (OutputStream output = connection.getOutputStream()) {
            output.write(body);
        }
        return read(connection);
    }

    private static Session finish(Context context, String site, Response login) throws IOException {
        Map<String, String> jar = new LinkedHashMap<>();
        collect(login.headers(), jar);

        JSONObject data = null;
        try {
            Response info = get(site, "/v/course_meta/user_info", build(jar));
            collect(info.headers(), jar);
            data = info.json().optJSONObject("data");
        } catch (IOException ignored) {
            // Profile cookies are optional; the login response cookie is authoritative.
        }
        JSONObject profile = data == null ? null
                : data.optJSONObject("user_profile") != null ? data.optJSONObject("user_profile")
                : data.optJSONObject("user");
        JSONObject loginData = login.json().optJSONObject("data");
        String userId = profile == null ? "" : profile.optString("user_id", profile.optString("id"));
        if (userId.isBlank() && loginData != null) {
            userId = loginData.optString("user_id", loginData.optString("id"));
        }
        if (userId.isBlank()) throw new IOException("登录成功但无法确认账号，请重新扫码");
        String cookie = build(jar);
        if (cookie.isBlank()) throw new IOException("登录未返回会话 Cookie，请重新扫码");
        String school = profile == null ? "" : profile.optString("school");
        if (school.isBlank() && data != null) school = data.optString("school_name");
        Session session = new Session(cookie, userId,
                profile == null ? "" : profile.optString("name", profile.optString("nickname")),
                school, "yuketang");
        save(context, session);
        return session;
    }

    private static void save(Context context, Session session) {
        List<Session> list = accounts(context);
        list.removeIf(item -> item.userId().equals(session.userId()));
        list.add(0, session);
        write(context, list, session.userId());
    }

    private static Response get(String site, String path, String cookie) throws IOException {
        HttpURLConnection connection = open(site, path);
        if (cookie != null && !cookie.isBlank()) connection.setRequestProperty("Cookie", cookie);
        return read(connection);
    }

    private static HttpURLConnection open(String site, String path) throws IOException {
        HttpURLConnection connection = (HttpURLConnection) new URL(site + path).openConnection();
        connection.setInstanceFollowRedirects(false);
        connection.setConnectTimeout(10000);
        connection.setReadTimeout(15000);
        connection.setRequestProperty("Accept", "application/json");
        connection.setRequestProperty("Referer", site + "/");
        connection.setRequestProperty("User-Agent", "Android");
        connection.setRequestProperty("brand", "google Pixel 9 Pro");
        connection.setRequestProperty("uuid", "");
        connection.setRequestProperty("buildnumber", "1610");
        connection.setRequestProperty("xtua", "client=app&tag=1.3.3&platform=Android");
        connection.setRequestProperty("systemversion", "16");
        connection.setRequestProperty("incremental", "14624737");
        connection.setRequestProperty("isphysicaldevice", "true");
        return connection;
    }

    private static Response read(HttpURLConnection connection) throws IOException {
        try {
            int status = connection.getResponseCode();
            InputStream input = status >= 400 ? connection.getErrorStream() : connection.getInputStream();
            if (input == null) throw new IOException("雨课堂未返回内容，HTTP " + status);
            ByteArrayOutputStream output = new ByteArrayOutputStream();
            byte[] buffer = new byte[8192];
            int count;
            while ((count = input.read(buffer)) != -1) {
                if (output.size() + count > 1024 * 1024) throw new IOException("登录响应过大");
                output.write(buffer, 0, count);
            }
            if (status >= 300 && status < 400) throw new IOException("登录接口返回重定向，HTTP " + status);
            JSONObject json = new JSONObject(output.toString(StandardCharsets.UTF_8));
            return new Response(json, connection.getHeaderFields());
        } catch (JSONException e) {
            throw new IOException("登录响应格式不受支持", e);
        } catch (SocketTimeoutException e) {
            throw new IOException("登录请求超时，请重试", e);
        } finally {
            connection.disconnect();
        }
    }

    private static void collect(Map<String, List<String>> headers, Map<String, String> jar) {
        if (headers == null) return;
        for (Map.Entry<String, List<String>> entry : headers.entrySet()) {
            if (entry.getKey() == null || !entry.getKey().equalsIgnoreCase("set-cookie")) continue;
            for (String line : entry.getValue()) {
                for (String piece : line.split(",(?=[^;]+=[^;]+)")) {
                    String pair = piece.split(";", 2)[0].trim();
                    int index = pair.indexOf('=');
                    if (index > 0) jar.put(pair.substring(0, index).trim(), pair.substring(index + 1).trim());
                }
            }
        }
    }

    private static String build(Map<String, String> jar) {
        StringBuilder cookie = new StringBuilder();
        for (Map.Entry<String, String> entry : jar.entrySet()) {
            if (cookie.length() > 0) cookie.append("; ");
            cookie.append(entry.getKey()).append('=').append(entry.getValue());
        }
        return cookie.toString();
    }

    private static void sleep(long millis) {
        try {
            Thread.sleep(millis);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }
}
