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

        policy.tried(true, 1000);
        check(policy.shouldTry(Reason.DROPPED, 1001), "tries again when it drops after staying on");

        policy.tried(false, 1000);
        check(policy.waiting(), "waits once Android has asked");
        check(!policy.shouldTry(Reason.DROPPED, Long.MAX_VALUE), "doesn't ask over and over");
        check(!policy.shouldTry(Reason.UNLOCKED, 1000 + Policy.ASK_AGAIN_MS - 1), "leaves an unlock soon after alone");
        check(policy.shouldTry(Reason.UNLOCKED, 1000 + Policy.ASK_AGAIN_MS), "tries at a later unlock");
        check(policy.shouldTry(Reason.NETWORK, 1001), "tries on another network");
        check(policy.shouldTry(Reason.STARTED, 1001), "tries when it's switched on");

        policy.isOn();
        check(policy.shouldTry(Reason.DROPPED, 1001), "tries again once its owner has allowed it");
        System.out.println("PolicyTest passed");
    }
}
