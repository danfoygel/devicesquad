package local.devicesquad.keeper;

/**
 * When to turn Wireless debugging back on. On an access point its owner hasn't allowed, Android turns it straight off
 * again and asks them; trying again at once would ask again, forever, so after that it waits for something to change.
 */
final class Policy {
    enum Reason { STARTED, DROPPED, NETWORK, UNLOCKED }

    /** How long after Android asked before unlocking the phone is worth another try. */
    static final long ASK_AGAIN_MS = 30 * 60 * 1000;

    /** Going off this soon after a try may be Android saying no late, on a busy phone; twice running, it is. */
    static final long SOON_MS = 10 * 1000;

    private boolean waiting;
    private boolean on;
    private long triedAt;
    /** When it last went off that soon; 0 when the next one would be the first. */
    private long soonDropAt;

    /** Whether to try now, for a phone that's on the Wi-Fi with Wireless debugging off. */
    boolean shouldTry(Reason reason, long now) {
        if (!waiting) return true;
        switch (reason) {
            case STARTED:
            case NETWORK: return true;
            case UNLOCKED: return now - triedAt >= ASK_AGAIN_MS;
            default: return false;
        }
    }

    /**
     * It was turned on, and this is whether it stayed on. When the Wi-Fi came or went meanwhile, that's what turned it
     * off, not its owner.
     */
    void tried(boolean stayedOn, boolean wifiChanged, long now) {
        on = stayedOn;
        waiting = !stayedOn && !wifiChanged;
        triedAt = now;
    }

    /** It went off by itself. */
    void dropped(long now) {
        if (!on) return;
        on = false;
        boolean soon = now - triedAt < SOON_MS;
        // Running: with just the one try since, not one from hours ago.
        if (soon && soonDropAt != 0 && now - soonDropAt < 2 * SOON_MS) {
            waiting = true;
            soon = false;
        }
        soonDropAt = soon ? now : 0;
    }

    /** This app is turning it off, to turn it on again. */
    void turningOff() {
        on = false;
    }

    /** It's on, whoever turned it on: Android does itself, when its owner taps Allow. */
    void isOn() {
        on = true;
        waiting = false;
    }

    /** Whether Android is asking its owner about this access point, or was told no. */
    boolean waiting() {
        return waiting;
    }
}
