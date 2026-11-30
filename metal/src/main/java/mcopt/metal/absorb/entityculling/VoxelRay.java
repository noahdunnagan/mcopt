package mcopt.metal.absorb.entityculling;

/**
 * The block-grid walk behind {@link EntityCulling}: is every one of a box's nine sample points (centre first, then the corners) on
 * the far side of a cell that draws as a full opaque cube? No Minecraft types here, so the walk, its two exempt cells (the eye's and
 * the target's) and the budget's fail-open can be checked on a plain JVM: {@code java -cp <classes> mcopt.metal.absorb.entityculling.VoxelRay}.
 *
 * <p>Rays are Amanatides-Woo walks over the cell grid, in ray-parameter units where 1 is the sample point: a cell boundary is
 * crossed every {@code |1/d|} of t, so the axis whose next crossing is nearest steps first. The cell holding the eye is exempt (a
 * player standing inside a block, or a box at the eye, is not culled by it) and so is the cell holding the sample point (a block
 * entity must not be culled by its own block, which can be a full cube).
 */
public final class VoxelRay {
	/** The box is entirely behind solid cells. */
	public static final int HIDDEN = 1;
	/** One sample point can see the eye. */
	public static final int VISIBLE = 0;
	/** The budget ran out first: the caller must draw, as vanilla would. */
	public static final int STARVED = 2;
	/** Unit-cube offsets of the sample points: the centre first, so a box that is visible (the usual answer) costs one ray. */
	static final double[][] SAMPLES = { { 0.5, 0.5, 0.5 }, { 0, 0, 0 }, { 1, 0, 0 }, { 0, 1, 0 }, { 0, 0, 1 }, { 1, 1, 0 }, { 1, 0, 1 }, { 0, 1, 1 }, { 1, 1, 1 } };
	/** Cells walked before a ray gives up and draws (a 512-block diagonal is past any view distance this ships with). */
	private static final int MAX_STEPS = 512;

	/** Whether the cell (x, y, z) draws as a full opaque cube (a block state's isSolidRender: no glass, water, leaves, fences, slabs). */
	public interface Occluder {
		boolean solid(int x, int y, int z);
	}

	private VoxelRay() {
	}

	/**
	 * HIDDEN when all nine sample points of the box are behind solid cells, VISIBLE as soon as one of them is not, STARVED when
	 * {@code budget[0]} (block reads) runs out first. {@code budget[0]} is decremented by the reads made, so the caller can report
	 * what the test cost.
	 */
	public static int visibility(double ex, double ey, double ez, double minX, double minY, double minZ, double maxX, double maxY, double maxZ,
		Occluder occluder, int[] budget) {
		double dx = maxX - minX, dy = maxY - minY, dz = maxZ - minZ;
		if (!(dx > 0) || !(dy > 0) || !(dz > 0)) return VISIBLE;
		for (double[] s : SAMPLES) {
			if (budget[0] <= 0) return STARVED;
			if (!blocked(ex, ey, ez, minX + s[0] * dx, minY + s[1] * dy, minZ + s[2] * dz, occluder, budget)) return budget[0] <= 0 ? STARVED : VISIBLE;
		}
		return HIDDEN;
	}

	/** One ray: true when a solid cell other than the eye's and the target's is between them. */
	static boolean blocked(double ex, double ey, double ez, double tx, double ty, double tz, Occluder occluder, int[] budget) {
		int x = floor(ex), y = floor(ey), z = floor(ez);
		int endX = floor(tx), endY = floor(ty), endZ = floor(tz);
		if (x == endX && y == endY && z == endZ) return false;
		double dx = tx - ex, dy = ty - ey, dz = tz - ez;
		int sx = dx > 0 ? 1 : dx < 0 ? -1 : 0, sy = dy > 0 ? 1 : dy < 0 ? -1 : 0, sz = dz > 0 ? 1 : dz < 0 ? -1 : 0;
		double tdx = sx == 0 ? Double.POSITIVE_INFINITY : Math.abs(1.0 / dx);
		double tdy = sy == 0 ? Double.POSITIVE_INFINITY : Math.abs(1.0 / dy);
		double tdz = sz == 0 ? Double.POSITIVE_INFINITY : Math.abs(1.0 / dz);
		double mx = sx == 0 ? Double.POSITIVE_INFINITY : (sx > 0 ? x + 1 - ex : ex - x) * tdx;
		double my = sy == 0 ? Double.POSITIVE_INFINITY : (sy > 0 ? y + 1 - ey : ey - y) * tdy;
		double mz = sz == 0 ? Double.POSITIVE_INFINITY : (sz > 0 ? z + 1 - ez : ez - z) * tdz;
		for (int i = 0; i < MAX_STEPS; i++) {
			if (mx <= my && mx <= mz) {
				x += sx;
				mx += tdx;
			} else if (my <= mz) {
				y += sy;
				my += tdy;
			} else {
				z += sz;
				mz += tdz;
			}
			if (x == endX && y == endY && z == endZ) return false;
			if (budget[0]-- <= 0) return false;
			if (occluder.solid(x, y, z)) return true;
		}
		return false;
	}

	private static int floor(double v) {
		int i = (int) v;
		return v < i ? i - 1 : i;
	}

	/** The self-check: a wall culls, a hole in it does not, the eye's and the target's own cells do not, and a spent budget fails open. */
	public static void main(String[] args) {
		// eye in cell (0,0,0), box 10 blocks east in cell (10,0,0), 1 block on a side
		check("open sky draws", VISIBLE, (x, y, z) -> false, 4096);
		check("wall culls", HIDDEN, (x, y, z) -> x == 5 && Math.abs(y) <= 3 && Math.abs(z) <= 3, 4096);
		check("wall touching the box culls", HIDDEN, (x, y, z) -> x == 9 && Math.abs(y) <= 3 && Math.abs(z) <= 3, 4096);
		check("a hole on the centre ray draws", VISIBLE, (x, y, z) -> x == 5 && Math.abs(y) <= 3 && Math.abs(z) <= 3 && !(y == 0 && z == 0), 4096);
		check("the eye's own cell does not cull", HIDDEN, (x, y, z) -> (x == 0 && y == 0 && z == 0) || (x == 5 && Math.abs(y) <= 3 && Math.abs(z) <= 3), 4096);
		check("the target's own cell does not cull", VISIBLE, (x, y, z) -> x == 10 && y == 0 && z == 0, 4096);
		check("solid south of the wall draws", VISIBLE, (x, y, z) -> x == 5 && y > 3, 4096);
		check("a spent budget fails open", STARVED, (x, y, z) -> x == 5, 0);
		System.out.println("VoxelRay: all checks passed");
	}

	private static void check(String name, int want, Occluder occluder, int budget) {
		int[] left = { budget };
		int got = visibility(0.5, 0.5, 0.5, 10.0, 0.0, 0.0, 11.0, 1.0, 1.0, occluder, left);
		if (got != want) throw new AssertionError(name + ": wanted " + want + ", got " + got);
		System.out.println("ok " + name);
	}
}
