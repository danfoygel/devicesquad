package local.devicesquad.keeper;

import local.devicesquad.keeper.Policy.Reason;

/** Run by build.sh, on the Mac. */
public final class PolicyTest {
    private static void check(boolean ok, String what) {
        if (!ok) throw new AssertionError(what);
    }

    public static void main(String[] args) {
        Policy policy = new Policy();
        for (Reason reason : Reason.values()) check(policy.shouldTry(reason, 0), "tries at first: " + reason);

        policy.tried(true, false, 1000);
        check(policy.shouldTry(Reason.DROPPED, 1001), "tries again when it drops after staying on");

        policy.tried(false, false, 1000);
        check(policy.waiting(), "waits once Android has asked");
        check(!policy.shouldTry(Reason.DROPPED, Long.MAX_VALUE), "doesn't ask over and over");
        check(!policy.shouldTry(Reason.UNLOCKED, 1000 + Policy.ASK_AGAIN_MS - 1), "leaves an unlock soon after alone");
        check(policy.shouldTry(Reason.UNLOCKED, 1000 + Policy.ASK_AGAIN_MS), "tries at a later unlock");
        check(policy.shouldTry(Reason.NETWORK, 1001), "tries on another network");
        check(policy.shouldTry(Reason.STARTED, 1001), "tries when it's switched on");

        policy.isOn();
        check(policy.shouldTry(Reason.DROPPED, 1001), "tries again once its owner has allowed it");

        policy = new Policy();
        policy.tried(false, true, 1000);
        check(!policy.waiting(), "the Wi-Fi changing meanwhile isn't a no");
        check(policy.shouldTry(Reason.NETWORK, 1001), "tries again after the Wi-Fi changed");

        policy = new Policy();
        policy.tried(true, false, 1000);
        policy.dropped(1001);
        check(policy.shouldTry(Reason.DROPPED, 1001), "one drop soon after a try isn't a no");
        policy.tried(true, false, 5000);
        policy.dropped(5001);
        check(!policy.shouldTry(Reason.DROPPED, 5001), "two running are: Android says no late on a busy phone");

        policy = new Policy();
        policy.tried(true, false, 1000);
        policy.dropped(1001);
        policy.tried(true, false, 5000);
        policy.dropped(5000 + Policy.SOON_MS);
        check(!policy.waiting(), "a later drop starts the count again");

        policy = new Policy();
        policy.tried(true, false, 1000);
        policy.dropped(1001);
        policy.tried(true, false, 5000);
        policy.isOn();
        policy.tried(true, false, 9000000);
        policy.dropped(9000001);
        check(!policy.waiting(), "one from long ago doesn't count");

        policy = new Policy();
        policy.tried(true, false, 1000);
        policy.turningOff();
        policy.dropped(1001);
        policy.tried(true, false, 5000);
        policy.dropped(5001);
        check(!policy.waiting(), "turning it off itself doesn't count");
        System.out.println("PolicyTest passed");
    }
}
