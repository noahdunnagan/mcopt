package mcopt.metal.absorb.distanthorizons;

import mcopt.metal.lod.Lod;
import mcopt.metal.lod.LodConfig;

/**
 * Distant Horizons absorbed into the far terrain: -Dmcopt.absorb.distanthorizons=true (default off, and the mixin plugin
 * also requires that DH itself isn't loaded and that the game is on the client).
 *
 * <p>The one behaviour DH has that our far terrain lacked on every path: while the far terrain draws, vanilla's chunk
 * fade-in is off. The far terrain's hand-off (Lod's mask) steps back from a chunk when the real terrain lists its surface
 * section for two frames (Lod.HANDOFF_FRAMES), which is the frame the section is first drawn, not the frame it is done
 * fading in: vanilla draws it from the fog colour towards its own over the section fade time (0.5 s by default), so the
 * pixels at the hand-off are the fog colour for that long while the far terrain that used to show the ground there is
 * already masked out. That is exactly what LodSeam's S_FOG counter counts ("terrain nearer than the hand-off zone's end
 * drawn in the fog's own color (a section fading in)", fogPx / fogHandoffPx in frames.csv).
 *
 * <p>DH solves it by writing 0 into Minecraft.options.chunkSectionFadeInTime once (MinecraftClientWrapper
 * .disableVanillaChunkFadeIn, from LodRenderer); that persists in options.txt and is a user setting. Here the value the
 * render states carry is zeroed per frame instead, only while the far terrain is actually drawing in the current level
 * (Lod.activeReach() > 0), so no option of the player's is written and a level without far terrain keeps vanilla's fade.
 * The object is the one GameRenderer fills and LevelRenderer (and mcopt's own near renderer, OwnLevelRendererMixin ->
 * OwnSeam.fadeMs) reads, so the one write covers vanilla's renderer, ours, and Sodium's if it ever loads.
 *
 * <p>Our own renderer already has the same cure behind -Dmcopt.lod.fade=instant (OwnSeam.FADE_INSTANT, the alpha
 * profile): this makes it automatic and extends it to the vanilla path, which had no cure at all. -Dmcopt.lod.fade keeps
 * its meaning; with this on the fade is zero either way.
 */
public final class DistantHorizonsAbsorb {
	/** -Dmcopt.absorb.distanthorizons=true: DH's behaviour, on our far terrain. */
	public static final boolean ON = Boolean.getBoolean("mcopt.absorb.distanthorizons");

	private DistantHorizonsAbsorb() {
	}

	/**
	 * Vanilla's section fade-in time, or 0 while the far terrain draws. Called once a frame from GameRenderer.extractOptions
	 * (SectionFadeMixin) with the value the game just filled in.
	 */
	public static double sectionFade(double vanilla) {
		return applied(ON, vanilla, reach());
	}

	/** Whether this build should zero the fade at all: the switch, and a far terrain that draws this frame. */
	static double applied(boolean on, double vanilla, float reach) {
		return on && reach > 0 ? 0 : vanilla;
	}

	/** The far terrain's reach this frame (0 when it doesn't draw), without loading anything of it when the switch is off. */
	private static float reach() {
		if (!LodConfig.ENABLED) return 0;
		try {
			return Lod.activeReach();
		} catch (Throwable t) {
			// (a far terrain that failed to start leaves vanilla's fade alone: never fatal for the frame)
			return 0;
		}
	}

	/** The switch's own check (java -cp <classes> mcopt.metal.absorb.distanthorizons.DistantHorizonsAbsorb). */
	public static void main(String[] args) {
		assert applied(true, 0.5, 8192) == 0 : "far terrain drawing: the fade is zero";
		assert applied(true, 0.5, 0) == 0.5 : "no far terrain this frame: vanilla's fade stands";
		assert applied(false, 0.5, 8192) == 0.5 : "switch off: vanilla's fade stands";
		System.out.println("mcopt-absorb distanthorizons: sectionFade checks pass");
	}
}
