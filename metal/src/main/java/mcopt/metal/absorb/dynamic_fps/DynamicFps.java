package mcopt.metal.absorb.dynamic_fps;

import com.mojang.blaze3d.platform.Window;
import net.minecraft.client.Minecraft;
import net.minecraft.client.player.LocalPlayer;

/**
 * -Dmcopt.absorb.dynamic_fps=true (off by default; mixins only with the flag, DynamicFpsMixinPlugin): the useful half of
 * Dynamic FPS without its menus, volume, battery or graphics states. While the game window is not focused (another app in
 * front, the window minimized to the Dock) the frame rate is capped, and while the player is idle in a level it is capped
 * too; the cap lifts on the next frame after focus or input comes back.
 *
 * <p>The cap is a min() applied at the return of the game's own {@code FramerateLimitTracker.getFramerateLimit} (see
 * DynamicFpsMixin), which is the single value vanilla stores per frame and later hands to
 * {@code FramerateLimiter.limitDisplayFPS}. So this rides on the game's fps limit machinery and on mcopt's precise wait
 * (FrameWait/FramerateLimiterMixin); it adds no second clock and no render-loop hook. Restoring is immediate in the same
 * sense: the next getFramerateLimit call sees the new focus/input state, so the worst delay is one limited frame
 * (66 ms at 15 fps).
 *
 * <p>Idle starts from the game's own input hook ({@code FramerateLimitTracker.onInputReceived}, fed by the keyboard and
 * mouse handlers) plus the player actually moving or turning from one frame to the next, so holding W or being pushed by
 * water is not idle. The vanilla "Reduce FPS when AFK" option is a separate, coarser cap (30 fps after 60 s, 10 after
 * 10 min); both can apply and the smaller wins.
 *
 * <p>ponytail: the hovered state (cursor over the window, another app focused) is not distinguished from unfocused, and
 * only the frame-rate part is absorbed; volume/graphics/battery/menu-uncap need code paths mcopt does not have. Add
 * SDL_GetWindowFlags'd hover if a visible-but-unfocused window at 15 fps is a problem.
 */
public final class DynamicFps {
	public static final boolean ON = Boolean.getBoolean("mcopt.absorb.dynamic_fps");
	/** While the window is not focused. 0 turns the unfocused cap off. */
	private static final int UNFOCUSED_FPS = fps("mcopt.absorb.dynamic_fps.unfocusedFps", 15);
	/** While focused and playing with no input or movement for idleSeconds. 0 turns the idle cap off. */
	private static final int IDLE_FPS = fps("mcopt.absorb.dynamic_fps.idleFps", 15);
	/** Silence in a level before the idle cap applies. 0 turns it off. */
	private static final long IDLE_NS = seconds("mcopt.absorb.dynamic_fps.idleSeconds", 300);
	private static final boolean LOG = Boolean.getBoolean("mcopt.absorb.dynamic_fps.log");
	private static final boolean IDLE = IDLE_FPS > 0 && IDLE_NS > 0;

	private static long lastActive = System.nanoTime();
	private static LocalPlayer lastPlayer;
	private static boolean havePose, wasFocused = true, wasInLevel;
	private static double lastX, lastY, lastZ;
	private static float lastYaw, lastPitch;
	private static String lastMode = "";

	private DynamicFps() {
	}

	/**
	 * Called with the limit the game would otherwise use, once per frame. Returns the capped limit (never raises it).
	 */
	public static int limit(int limit) {
		if (!ON) return limit;
		Minecraft mc = Minecraft.getInstance();
		if (mc == null) return limit;
		Window window = mc.getWindow();
		if (window == null) return limit;

		long now = System.nanoTime();
		LocalPlayer player = mc.player;
		boolean inLevel = mc.level != null;

		// Moving, falling or turning counts too: holding W sends no new events, and a player carried by water is playing.
		// Value reads, not position()/getLookAngle(), which allocate, and this runs every frame.
		if (player != lastPlayer) {
			lastPlayer = player;
			havePose = false;
			lastActive = now;
		}
		if (player != null) {
			double x = player.getX(), y = player.getY(), z = player.getZ();
			float yaw = player.getYRot(), pitch = player.getXRot();
			if (!havePose || x != lastX || y != lastY || z != lastZ || yaw != lastYaw || pitch != lastPitch) {
				lastActive = now;
			}
			lastX = x;
			lastY = y;
			lastZ = z;
			lastYaw = yaw;
			lastPitch = pitch;
			havePose = true;
		}

		boolean focused = window.isFocused();
		if (focused && !wasFocused) lastActive = now; // returning to the game is activity
		wasFocused = focused;
		if (inLevel != wasInLevel) { // joining/leaving a level starts a fresh idle countdown
			wasInLevel = inLevel;
			lastActive = now;
		}

		String mode = "focused";
		int cap = limit;
		if (!focused && UNFOCUSED_FPS > 0) {
			mode = "unfocused";
			cap = UNFOCUSED_FPS;
		} else if (focused && inLevel && IDLE && now - lastActive >= IDLE_NS) {
			mode = "idle";
			cap = IDLE_FPS;
		}

		int result = Math.min(limit, cap);
		if (LOG && !mode.equals(lastMode)) {
			lastMode = mode;
			if (result < limit) System.out.printf("mcopt-dynamicfps: %s, capped at %d fps (was %d)%n", mode, result, limit);
			else System.out.printf("mcopt-dynamicfps: %s, no cap (%d fps)%n", mode, result);
		}
		return result;
	}

	/** FramerateLimitTracker.onInputReceived: every key press and mouse move/button/scroll is activity. */
	public static void onInput() {
		lastActive = System.nanoTime();
	}

	private static int fps(String key, int def) {
		int v = Integer.getInteger(key, def);
		return v > 0 ? v : 0;
	}

	private static long seconds(String key, long def) {
		long v = Long.getLong(key, def);
		return v > 0 ? v * 1_000_000_000L : 0;
	}
}
