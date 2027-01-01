package local.devicesquad.keeper;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.database.ContentObserver;
import android.net.ConnectivityManager;
import android.net.Network;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.PowerManager;
import android.os.SystemClock;
import android.provider.Settings;
import android.util.Log;

/** Watches Wireless debugging, and turns it back on when Android turns it off. */
public final class KeeperService extends Service {
    private static final String TAG = "DebugKeeper";
    private static final String CHANNEL = "keeping";

    /** Lets a change of access point finish first: Android would turn it off again in the middle of one. */
    private static final long SETTLE_MS = 3000;
    /** By then Android has turned it off again, if it's going to. */
    private static final long CHECK_MS = 2000;

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Policy policy = new Policy();
    private ConnectivityManager connectivity;
    private PowerManager.WakeLock awake;
    private Network wifi;
    private boolean checking;
    /** Whether the Wi-Fi came or went while checking. */
    private boolean wifiChanged;
    private Policy.Reason reason;
    private String shown;

    private final Runnable attempt = this::attempt;
    private final Runnable check = this::check;

    private final ContentObserver setting = new ContentObserver(handler) {
        @Override public void onChange(boolean selfChange) {
            if (checking) return;  // check() looks
            if (Phone.debuggingOn(KeeperService.this)) {
                policy.isOn();
                show();
            } else {
                policy.dropped(SystemClock.elapsedRealtime());
                schedule(Policy.Reason.DROPPED);
            }
        }
    };

    private final ConnectivityManager.NetworkCallback network = new ConnectivityManager.NetworkCallback() {
        @Override public void onAvailable(Network network) {
            wifi = network;
            wifiChanged = true;
            schedule(Policy.Reason.NETWORK);
        }

        @Override public void onLost(Network network) {
            if (network.equals(wifi)) wifi = null;
            wifiChanged = true;
            show();
        }
    };

    private final BroadcastReceiver unlocked = new BroadcastReceiver() {
        @Override public void onReceive(Context context, Intent intent) {
            schedule(Policy.Reason.UNLOCKED);
        }
    };

    static void start(Context context) {
        context.startForegroundService(new Intent(context, KeeperService.class));
    }

    static void stop(Context context) {
        context.stopService(new Intent(context, KeeperService.class));
    }

    @Override public void onCreate() {
        NotificationChannel channel =
                new NotificationChannel(CHANNEL, "Keeping it on", NotificationManager.IMPORTANCE_MIN);
        getSystemService(NotificationManager.class).createNotificationChannel(channel);
        Phone.justInstalled(this);
        shown = status();
        startForeground(1, notification(shown));

        awake = getSystemService(PowerManager.class).newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "DebugKeeper:retry");
        awake.setReferenceCounted(false);
        getContentResolver().registerContentObserver(
                Settings.Global.getUriFor(Phone.WIRELESS_DEBUGGING), false, setting);
        getContentResolver().registerContentObserver(
                Settings.Global.getUriFor(Settings.Global.DEVELOPMENT_SETTINGS_ENABLED), false, setting);
        connectivity = getSystemService(ConnectivityManager.class);
        connectivity.registerNetworkCallback(
                new NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(),
                network, handler);
        registerReceiver(unlocked, new IntentFilter(Intent.ACTION_USER_PRESENT));
    }

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null) schedule(Policy.Reason.STARTED);
        return START_STICKY;
    }

    @Override public void onDestroy() {
        handler.removeCallbacksAndMessages(null);
        getContentResolver().unregisterContentObserver(setting);
        connectivity.unregisterNetworkCallback(network);
        unregisterReceiver(unlocked);
        awake.release();
    }

    @Override public IBinder onBind(Intent intent) {
        return null;
    }

    private void schedule(Policy.Reason why) {
        if (checking) return;  // check() tries again if the Wi-Fi changed; nothing else is worth it so soon
        // Of several at once, the one that's reason enough by itself.
        if (!handler.hasCallbacks(attempt) || policy.shouldTry(why, SystemClock.elapsedRealtime())) reason = why;
        awake.acquire(SETTLE_MS + CHECK_MS + 5000);  // it lets go by itself
        handler.removeCallbacks(attempt);
        handler.postDelayed(attempt, SETTLE_MS);
    }

    private void attempt() {
        if (Phone.debuggingOn(this)) {
            policy.isOn();
            if (renew()) return;
        } else if (wifi != null && Phone.allowed(this) && Phone.developerOptionsOn(this)
                && policy.shouldTry(reason, SystemClock.elapsedRealtime())) {
            Log.i(TAG, "Turning Wireless debugging on: " + reason);
            checking = true;
            wifiChanged = false;
            Phone.setDebugging(this, true);
            handler.postDelayed(check, CHECK_MS);
            return;
        }
        done();
    }

    private void check() {
        checking = false;
        boolean on = Phone.debuggingOn(this);
        policy.tried(on, wifiChanged, SystemClock.elapsedRealtime());
        Log.i(TAG, on ? "It's on" : wifiChanged ? "The Wi-Fi changed meanwhile"
                : "Android turned it off again: it needs allowing on this access point");
        if (!on && wifiChanged) {
            show();
            schedule(Policy.Reason.NETWORK);
            return;
        }
        if (on && renew()) return;
        done();
    }

    /** Once after each restart, turns it off, to be turned on again as when it drops; whether it did. */
    private boolean renew() {
        if (wifi == null || !Phone.allowed(this) || !Phone.needsRenewing(this)) return false;
        Log.i(TAG, "Turning it off and on again: the first time since the phone restarted");
        Phone.setRenewed(this);
        policy.turningOff();
        Phone.setDebugging(this, false);
        schedule(Policy.Reason.DROPPED);
        return true;
    }

    private void done() {
        show();
        awake.release();
    }

    private String status() {
        if (!Phone.allowed(this)) return "Needs permission: run install.sh on your Mac";
        if (!Phone.developerOptionsOn(this)) return "Developer options are off";
        if (Phone.debuggingOn(this)) return "Wireless debugging is on";
        if (wifi == null) return "Waiting for Wi-Fi";
        if (policy.waiting()) return "Not allowed on this access point yet";
        return "Turning Wireless debugging on…";
    }

    private void show() {
        String now = status();
        if (now.equals(shown)) return;
        shown = now;
        getSystemService(NotificationManager.class).notify(1, notification(now));
    }

    private Notification notification(String text) {
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class),
                PendingIntent.FLAG_IMMUTABLE);
        return new Notification.Builder(this, CHANNEL)
                .setSmallIcon(R.drawable.status)
                .setContentTitle(text)
                .setContentIntent(open)
                .setOngoing(true)
                .build();
    }
}
