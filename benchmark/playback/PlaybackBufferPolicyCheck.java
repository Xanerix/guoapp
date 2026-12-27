import com.guoapp.PlaybackBufferPolicy;

public class PlaybackBufferPolicyCheck {
    private static int checks;

    private static void check(boolean condition, String name) {
        if (!condition) throw new AssertionError(name);
        checks++;
    }

    public static void main(String[] args) {
        PlaybackBufferPolicy policy = new PlaybackBufferPolicy();
        check(!policy.canStart(false, 0, 120, 190), "respect initial floor");
        check(policy.canStart(true, 0, 180, 350), "healthy startup");
        check(!policy.canStart(true, 0, 330, 340), "low headroom");
        check(policy.canStart(true, 0, 425, 400), "start as soon as the weak-link reserve is filled");
        check(!policy.canStart(false, 0, 425, 400), "never override player startup constraints");
        check(policy.canStart(true, 0, 600, 280), "do not extend a slow initial transfer");
        check(policy.canStart(true, 0, 610, 600), "startup reserve available");
        check(policy.canStart(true, 0, 800, 320), "bounded extra wait");
        check(policy.canStart(false, 15000000, 100, 190), "fast seek");
        check(!policy.canStart(false, 15000000, 180, 190), "slow seek");
        check(!policy.canStart(false, 15000000, 60, 200), "insufficient seek sample");
        check(!policy.canResume(2000, 1000, 370), "first sample");
        check(!policy.canResume(2090, 1000, 750), "insufficient recovery sample");
        check(policy.canResume(2150, 1000, 670), "strong recovery");
        check(!policy.canResume(4700, 3500, 390), "new interruption");
        check(!policy.canResume(4900, 3500, 800), "repeated interruption");
        check(policy.canResume(4960, 3500, 900), "safe repeated recovery");
        check(!policy.canResume(20000, 19000, 400), "new recovery window");
        check(!policy.canResume(20600, 19000, 900), "supply below consumption");
        check(policy.canResume(20650, 19000, 1160), "sustained supply");
        check(!policy.canResume(22000, 19000, 1350), "stale window");
        check(!policy.canResume(22010, 19000, 110), "buffer drained");
        check(!policy.canResume(22050, 19000, 680), "do not resume after one burst");
        System.out.println("Playback buffer checks passed: " + checks);
    }
}
