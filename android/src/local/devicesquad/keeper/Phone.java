package local.devicesquad.keeper;

import android.Manifest;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.provider.Settings;

/** The phone's settings, and this app's one of its own. */
final class Phone {
    /** Settings.Global.ADB_WIFI_ENABLED, which the SDK leaves out. */
    static final String WIRELESS_DEBUGGING = "adb_wifi_enabled";

    /** The restart (Android counts them) it was last turned off and on in. */
    private static final String RENEWED = "renewedAtBoot";

    private Phone() {}

    static boolean debuggingOn(Context context) {
        return Settings.Global.getInt(context.getContentResolver(), WIRELESS_DEBUGGING, 0) == 1;
    }

    static void setDebugging(Context context, boolean on) {
        Settings.Global.putInt(context.getContentResolver(), WIRELESS_DEBUGGING, on ? 1 : 0);
    }

    /**
     * Whether Wireless debugging has yet to be turned off and on since the phone restarted. Until it has, it can be on
     * without the phone announcing itself on the Wi-Fi, so nothing finds it: Android's own record that it was on
     * outlives the restart, and turning it on then changes nothing.
     */
    static boolean needsRenewing(Context context) {
        return prefs(context).getInt(RENEWED, boots(context)) != boots(context);
    }

    /** The first time it runs, it leaves things be until the next restart: a connection may be in use. */
    static void justInstalled(Context context) {
        if (!prefs(context).contains(RENEWED)) setRenewed(context);
    }

    static void setRenewed(Context context) {
        prefs(context).edit().putInt(RENEWED, boots(context)).commit();
    }

    private static int boots(Context context) {
        return Settings.Global.getInt(context.getContentResolver(), Settings.Global.BOOT_COUNT, 0);
    }

    /** With Developer options off, its owner wants no debugging at all. */
    static boolean developerOptionsOn(Context context) {
        return Settings.Global.getInt(context.getContentResolver(),
                Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1;
    }

    static boolean allowed(Context context) {
        return context.checkSelfPermission(Manifest.permission.WRITE_SECURE_SETTINGS)
                == PackageManager.PERMISSION_GRANTED;
    }

    /** The app's switch. On from the start: installing it is asking for it. */
    static boolean keeping(Context context) {
        return prefs(context).getBoolean("keeping", true);
    }

    static void setKeeping(Context context, boolean on) {
        prefs(context).edit().putBoolean("keeping", on).apply();
    }

    private static SharedPreferences prefs(Context context) {
        return context.getSharedPreferences("keeper", Context.MODE_PRIVATE);
    }
}
