package io.github.rainstudent;

import android.content.Context;
import android.content.SharedPreferences;

/** 自动签到 / 巡课签到开关与延迟；按账号隔离，默认全关。 */
final class SignPrefs {
    static final int MIN_DELAY = 25;
    static final int MAX_DELAY = 90;
    static final int DEFAULT_DELAY = 30;

    private SignPrefs() {}

    private static SharedPreferences prefs(Context context) {
        return context.getSharedPreferences("app", Context.MODE_PRIVATE);
    }

    static boolean auto(Context context, String uid) {
        return prefs(context).getBoolean("autoSign:" + uid, false);
    }

    static void setAuto(Context context, String uid, boolean enabled) {
        prefs(context).edit().putBoolean("autoSign:" + uid, enabled).apply();
    }

    static boolean patrol(Context context, String uid) {
        return prefs(context).getBoolean("patrolSign:" + uid, false);
    }

    static void setPatrol(Context context, String uid, boolean enabled) {
        prefs(context).edit().putBoolean("patrolSign:" + uid, enabled).apply();
    }

    static int delay(Context context, String uid) {
        int value = prefs(context).getInt("signDelay:" + uid, DEFAULT_DELAY);
        return Math.max(MIN_DELAY, Math.min(MAX_DELAY, value));
    }

    static void setDelay(Context context, String uid, int seconds) {
        int value = Math.max(MIN_DELAY, Math.min(MAX_DELAY, seconds));
        prefs(context).edit().putInt("signDelay:" + uid, value).apply();
    }

    /** 清除某个账号的自动签到偏好。 */
    static void clear(Context context, String uid) {
        prefs(context).edit()
                .remove("autoSign:" + uid)
                .remove("patrolSign:" + uid)
                .remove("signDelay:" + uid)
                .apply();
    }
}
