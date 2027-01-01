package local.devicesquad.keeper;

import android.app.Activity;
import android.content.Intent;
import android.content.res.Configuration;
import android.database.ContentObserver;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.PowerManager;
import android.provider.Settings;
import android.view.WindowInsetsController;
import android.widget.Button;
import android.widget.LinearLayout;
import android.widget.Switch;
import android.widget.TextView;

/** The switch, and what's in its way. */
public final class MainActivity extends Activity {
    private TextView status;
    private Button battery;

    private final ContentObserver setting = new ContentObserver(new Handler(Looper.getMainLooper())) {
        @Override public void onChange(boolean selfChange) {
            show();
        }
    };

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        int gap = Math.round(24 * getResources().getDisplayMetrics().density);
        LinearLayout page = new LinearLayout(this);
        page.setOrientation(LinearLayout.VERTICAL);
        page.setPadding(gap, gap, gap, gap);

        Switch keep = new Switch(this);
        keep.setText("Keep Wireless debugging on");
        keep.setTextSize(18);
        keep.setChecked(Phone.keeping(this));
        keep.setOnCheckedChangeListener((view, on) -> {
            Phone.setKeeping(this, on);
            if (on) KeeperService.start(this);
            else KeeperService.stop(this);
            show();
        });
        page.addView(keep);

        status = new TextView(this);
        status.setTextSize(16);
        status.setPadding(0, gap, 0, gap);
        page.addView(status);

        battery = new Button(this);
        battery.setText("Battery settings");
        battery.setOnClickListener(view ->
                startActivity(new Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)));
        page.addView(battery);

        LinearLayout root = new LinearLayout(this);
        root.setFitsSystemWindows(true);
        root.addView(page, new LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT));
        setContentView(root);

        // Dark icons in the status bar, on the light page.
        boolean night = (getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK)
                == Configuration.UI_MODE_NIGHT_YES;
        int light = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS;
        getWindow().getInsetsController().setSystemBarsAppearance(night ? 0 : light, light);
    }

    /** Not in onResume: that comes again when Android's prompt closes, and a No would bring the prompt straight back. */
    @Override protected void onStart() {
        super.onStart();
        if (Phone.keeping(this)) KeeperService.start(this);
    }

    @Override protected void onResume() {
        super.onResume();
        getContentResolver().registerContentObserver(
                Settings.Global.getUriFor(Phone.WIRELESS_DEBUGGING), false, setting);
        show();
    }

    @Override protected void onPause() {
        super.onPause();
        getContentResolver().unregisterContentObserver(setting);
    }

    private void show() {
        StringBuilder text = new StringBuilder(
                Phone.debuggingOn(this) ? "Wireless debugging is on." : "Wireless debugging is off.");
        if (!Phone.allowed(this)) {
            text.append("\n\nThis app isn't allowed to turn it on yet. Plug the phone into your Mac and run "
                    + "android/install.sh.");
        }
        if (!Phone.developerOptionsOn(this)) text.append("\n\nDeveloper options are off, so it stays off.");
        boolean optimized = !getSystemService(PowerManager.class).isIgnoringBatteryOptimizations(getPackageName());
        if (optimized) {
            text.append("\n\nAndroid may stop this app to save battery. In Battery settings, set Debug Keeper to "
                    + "not optimized.");
        }
        text.append("\n\nIf Android asks to allow wireless debugging on this network, tick Always allow. It asks once "
                + "for each access point, so on a mesh Wi-Fi it asks again near each one.");
        status.setText(text);
        battery.setVisibility(optimized ? Button.VISIBLE : Button.GONE);
    }
}
