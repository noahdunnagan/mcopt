package mcopt.metal.absorb.entityculling;

import net.minecraft.client.Camera;
import net.minecraft.client.Minecraft;
import net.minecraft.client.player.LocalPlayer;
import net.minecraft.client.renderer.culling.Frustum;
import net.minecraft.client.renderer.state.level.LevelRenderState;
import net.minecraft.core.BlockPos;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.Leashable;
import net.minecraft.world.level.Level;
import net.minecraft.world.level.block.entity.BlockEntity;
import net.minecraft.world.phys.AABB;
import net.minecraft.world.phys.shapes.VoxelShape;

/**
 * -Dmcopt.absorb.entityculling=true|ab: skips the extraction (and so the drawing) of entities and block entities that cannot be
 * seen this frame, at the granularity of the box each one draws rather than the 16-block section it stands in.
 *
 * <p>What 26.3 already culls, and so what is left here: {@code LevelExtractor.isEntityVisible} runs
 * {@code EntityRenderDispatcher.shouldRender} (the frustum test) and then {@code LevelRenderer.isSectionCompiledAndVisible} for the
 * entity's block position, so an entity behind terrain whose section the occlusion graph did not reach is already skipped, and a
 * block entity is only extracted when its section is in vanilla's visible list. What neither does is look inside a visible
 * section: a chest behind a wall of the same section, a cow behind the nearest corner of one, still gets a render state built
 * every frame. This class answers that with one question per box (VoxelRay): can every one of the box's nine sample points only be
 * seen through a block that draws as a full opaque cube? Glass, water, leaves, fences and slabs are not occluders, so nothing is
 * culled through them.
 *
 * <p>Cost is bounded: sample points are tried centre first, so a box that is visible (the usual answer) stops after one ray, and a
 * per-frame budget of block reads ({@code -Dmcopt.absorb.entityculling.budget}, 32768) fails open (draws) once spent.
 *
 * <p>Off by default: without the property the mixin config's plugin applies none of it. {@code =ab} alternates per frame between
 * culling and not and prints both arms, because a run-to-run comparison of a lever this small is mostly noise.
 */
public final class EntityCulling {
	private static final String PROP = "mcopt.absorb.entityculling";
	public static final boolean AB = "ab".equals(System.getProperty(PROP, "").trim());
	public static final boolean ON = Boolean.getBoolean(PROP) || AB;
	/** Block reads allowed per frame; past it boxes are drawn as vanilla draws them. */
	private static final int BUDGET = Integer.getInteger("mcopt.absorb.entityculling.budget", 32768);
	/** How far a block entity's box is grown before the occlusion test, for models that reach past their block (banners, bells). */
	private static final double BE_SLACK = Double.parseDouble(System.getProperty("mcopt.absorb.entityculling.beSlack", "0.5"));
	/** Boxes closer than this to the eye are never culled: at that range a few rays say little and nothing is saved. */
	private static final double NEAR_SQ = 16.0;
	private static final BlockPos.MutableBlockPos POS = new BlockPos.MutableBlockPos();
	/** The level the walk asks about, set per box (with POS), so the walk allocates nothing per entity. */
	private static Level rayLevel;
	/** One lambda for the whole run: it reads the two statics above. */
	private static final VoxelRay.Occluder SOLID = (x, y, z) -> rayLevel.getBlockState(POS.set(x, y, z)).isSolidRender();
	private static final int[] budgetBox = new int[1];

	private static Frustum frustum;
	/** 0: culling off (ab's other arm), 1: on. Only {@code =ab} ever uses 0. */
	private static int arm = 1;
	/** Block reads left this frame. */
	private static int left;
	private static long frame;
	private static long lastPrint = System.nanoTime();
	/** Per arm, in the current 5 s window: block states read, ns inside the test, frames, and the counts below. */
	private static final long[] reads = new long[2], ns = new long[2], frames = new long[2];
	private static final int[] beStates = new int[2], beTested = new int[2], beCulled = new int[2], entTested = new int[2], entCulled = new int[2], starved = new int[2];

	private EntityCulling() {
	}

	/**
	 * Render thread, first thing in the frame's extraction: this frame's frustum, which is the camera's own (LevelExtractor reads
	 * the same one a few instructions later) so it is current even on frames where vanilla's applyFrustum does not run. The frustum
	 * is only trusted when its camera position is the camera's: an unprepared one would reject every box and cull the world.
	 */
	public static void beginFrame(Camera camera) {
		if (!ON) return;
		frame++;
		arm = AB ? (int) (frame & 1) : 1;
		left = BUDGET;
		frustum = null;
		try {
			Frustum f = camera.getCullFrustum();
			net.minecraft.world.phys.Vec3 p = camera.position();
			if (f != null && p != null && Math.abs(f.getCamX() - p.x) < 1e-6 && Math.abs(f.getCamY() - p.y) < 1e-6 && Math.abs(f.getCamZ() - p.z) < 1e-6) frustum = f;
		} catch (Throwable t) {
			// no usable frustum this frame: cull nothing, vanilla's own section culling still applies
		}
	}

	/** Render thread, after extraction: block entity render states vanilla ended this arm's frame with, then the 5 s line. */
	public static void endFrame(LevelRenderState state) {
		if (!ON) return;
		int a = arm;
		frames[a]++;
		beStates[a] += state.blockEntityRenderStates.size();
		long now = System.nanoTime();
		if (now - lastPrint < 5_000_000_000L) return;
		lastPrint = now;
		if (frames[1] > 0) print();
		fill(reads);
		fill(ns);
		fill(frames);
		fill(beStates);
		fill(beTested);
		fill(beCulled);
		fill(entTested);
		fill(entCulled);
		fill(starved);
	}

	private static void print() {
		double us = ns[1] / 1e3 / Math.max(1, frames[1]);
		String hint = starved[1] > 0 ? " (budget hit " + starved[1] + "x)" : "";
		if (AB && frames[0] > 0) {
			double off = (double) beStates[0] / frames[0], on = (double) beStates[1] / frames[1];
			System.out.printf("mcopt-absorb entityculling: block entity render states/frame off %.1f on %.1f (%+.1f%%); on arm culled be %.1f%% of %d, ent %.1f%% of %d; "
				+ "%.1f us/frame, %.0f block reads/frame%s%n", off, on, 100 * (on / off - 1), 100.0 * beCulled[1] / Math.max(1, beTested[1]), beTested[1],
				100.0 * entCulled[1] / Math.max(1, entTested[1]), entTested[1], us, (double) reads[1] / Math.max(1, frames[1]), hint);
		} else {
			System.out.printf("mcopt-absorb entityculling: be %d/frame, culled %.1f%% of %d; ent %d/frame, culled %.1f%% of %d; %.1f us/frame, %.0f block reads/frame%s%n",
				beStates[1] / Math.max(1, frames[1]), 100.0 * beCulled[1] / Math.max(1, beTested[1]), beTested[1], entTested[1] / Math.max(1, frames[1]),
				100.0 * entCulled[1] / Math.max(1, entTested[1]), entTested[1], us, (double) reads[1] / Math.max(1, frames[1]), hint);
		}
	}

	private static void fill(long[] a) {
		java.util.Arrays.fill(a, 0);
	}

	private static void fill(int[] a) {
		java.util.Arrays.fill(a, 0);
	}

	/**
	 * Whether {@code tryExtractRenderState} can answer null for this block entity. {@code globallyRendered} ones are the off-screen
	 * renderers vanilla keeps in its own set (beacon beams, end portals, structure voids): never culled.
	 */
	public static boolean cullBlockEntity(BlockEntity be, boolean globallyRendered) {
		if (!ON || arm == 0 || globallyRendered) return false;
		Frustum f = frustum;
		Level level = be.getLevel();
		if (f == null || level == null) return false;
		int a = arm;
		AABB box = blockEntityBox(be, level);
		if (!f.isVisible(box.inflate(1.0 + BE_SLACK))) {
			beTested[a]++;
			beCulled[a]++;
			return true;
		}
		if (left <= 0) {
			starved[a]++;
			return false;
		}
		long t0 = System.nanoTime();
		boolean hidden = hidden(level, f.getCamX(), f.getCamY(), f.getCamZ(), box.inflate(BE_SLACK), a);
		ns[a] += System.nanoTime() - t0;
		beTested[a]++;
		if (hidden) beCulled[a]++;
		return hidden;
	}

	/**
	 * Whether vanilla's {@code shouldRender} can answer false for this entity after it already answered true: the entity is in the
	 * frustum (that is what true means there) and only terrain between it and the eye can still hide it.
	 */
	public static boolean cullEntity(Entity entity, AABB box, double camX, double camY, double camZ, boolean affectedByCulling) {
		if (!ON || arm == 0 || !affectedByCulling) return false;
		Minecraft mc = Minecraft.getInstance();
		LocalPlayer player = mc.player;
		if (entity == player) return false; // first and third person both draw the camera entity
		if (mc.shouldEntityAppearGlowing(entity)) return false; // its outline is drawn through walls
		if (entity instanceof Leashable leashable && leashable.getLeashHolder() != null) return false; // the leash is its own visibility test
		double dx = entity.getX() - camX, dy = entity.getY() - camY, dz = entity.getZ() - camZ;
		if (dx * dx + dy * dy + dz * dz < NEAR_SQ) return false;
		Level level = entity.level();
		if (box == null || level == null || box.hasNaN()) return false;
		if (left <= 0) {
			starved[arm]++;
			return false;
		}
		int a = arm;
		long t0 = System.nanoTime();
		boolean hidden = hidden(level, camX, camY, camZ, box.inflate(0.5), a);
		ns[a] += System.nanoTime() - t0;
		entTested[a]++;
		if (hidden) entCulled[a]++;
		return hidden;
	}

	/**
	 * The block entity's own block, or how far the block's visual shape reaches when it reaches past that block, so a sign post or
	 * a hopper's bowl is the box and not the whole cell.
	 */
	private static AABB blockEntityBox(BlockEntity be, Level level) {
		BlockPos pos = be.getBlockPos();
		AABB cube = new AABB(pos);
		try {
			VoxelShape shape = be.getBlockState().getShape(level, pos);
			if (shape.isEmpty()) return cube;
			AABB bounds = shape.bounds().move(pos);
			boolean outside = bounds.minX < cube.minX || bounds.maxX > cube.maxX || bounds.minY < cube.minY || bounds.maxY > cube.maxY
				|| bounds.minZ < cube.minZ || bounds.maxZ > cube.maxZ;
			return outside ? bounds : cube;
		} catch (Throwable t) {
			return cube;
		}
	}

	/** VoxelRay over the level, with this frame's budget spent and the reads counted. */
	private static boolean hidden(Level level, double ex, double ey, double ez, AABB box, int a) {
		rayLevel = level;
		budgetBox[0] = left;
		int r = VoxelRay.visibility(ex, ey, ez, box.minX, box.minY, box.minZ, box.maxX, box.maxY, box.maxZ, SOLID, budgetBox);
		reads[a] += left - budgetBox[0];
		left = budgetBox[0];
		if (r == VoxelRay.STARVED) {
			starved[a]++;
			return false;
		}
		return r == VoxelRay.HIDDEN;
	}
}
