package local.devicesquad.keeper;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/** Starts it again after the phone restarts, or this app is updated. */
public final class StartReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context context, Intent intent) {
        if (Phone.keeping(context)) KeeperService.start(context);
    }
}
