package mcopt.metal.absorb.moreculling;

/**
 * Which side of a sign its text faces, as pure arithmetic so the geometry can be checked without the game:
 * {@code java metal/src/main/java/mcopt/metal/absorb/moreculling/SignSide.java}.
 *
 * <p>Vanilla draws sign text as a flat, single-sided font: the front text sits at local +z and its pose is rotated by
 * {@code -angle} about Y ({@code HangingSignRenderer.textTransformation}; wall signs pass {@code facing.toYRot()}, ground
 * signs {@code RotationSegment.convertToDegrees(rotation)}). The front normal of a ground sign is therefore
 * {@code (-sin angle, cos angle)} in the x/z plane and that of a wall sign is its FACING's step; the camera is on the
 * front side when its offset from the sign's centre has a positive dot product with that normal, and the back text is on
 * the opposite side. Offsets are world x/z deltas (camera minus centre), in blocks.
 */
public final class SignSide {
	private SignSide() {
	}

	/** A wall-mounted sign (wall sign, wall hanging sign): its front text faces {@code FACING}. */
	public static boolean wallFront(double dx, double dz, int stepX, int stepZ) {
		return dx * stepX + dz * stepZ > 0.0;
	}

	/** A free-standing sign (standing sign, ceiling hanging sign): its front text faces the ROTATION normal. */
	public static boolean groundFront(double dx, double dz, int rotation) {
		double angle = rotation * (Math.PI / 8.0); // 22.5 degrees per RotationSegment step
		return -dx * Math.sin(angle) + dz * Math.cos(angle) > 0.0;
	}

	/** Self-check: the rotation to side mapping, and that opposite points are never both on the front side. */
	public static void main(String[] strings) {
		// ROTATION 0 faces south (+z), 4 west (-x), 8 north (-z), 12 east (+x).
		check(groundFront(0, 1, 0) && !groundFront(0, -1, 0), "rotation 0 faces south");
		check(groundFront(-1, 0, 4) && !groundFront(1, 0, 4), "rotation 4 faces west");
		check(groundFront(0, -1, 8) && !groundFront(0, 1, 8), "rotation 8 faces north");
		check(groundFront(1, 0, 12) && !groundFront(-1, 0, 12), "rotation 12 faces east");
		// FACING steps: south (0, 1), west (-1, 0), north (0, -1), east (1, 0).
		check(wallFront(0, 1, 0, 1) && !wallFront(0, -1, 0, 1), "wall sign facing south");
		check(wallFront(-1, 0, -1, 0) && !wallFront(1, 0, -1, 0), "wall sign facing west");
		// For every rotation and 16 directions around the sign, two opposite cameras are never both on the front side
		// (on the plane itself neither is: the text is edge-on there, and vanilla's cull keeps it).
		for (int rotation = 0; rotation < 16; rotation++) {
			for (int i = 0; i < 16; i++) {
				double a = i * (Math.PI / 8.0), dx = Math.cos(a) * 3, dz = Math.sin(a) * 3;
				check(!(groundFront(dx, dz, rotation) && groundFront(-dx, -dz, rotation)), "rotation " + rotation + " is one-sided at " + i);
			}
			double a = Math.PI / 16, dx = Math.cos(a) * 3, dz = Math.sin(a) * 3; // a diagonal is never on the plane
			check(groundFront(dx, dz, rotation) != groundFront(-dx, -dz, rotation), "rotation " + rotation + " picks a side on the diagonal");
		}
		System.out.println("SignSide OK (rotation/wall side math)");
	}

	private static void check(boolean ok, String what) {
		if (!ok) throw new AssertionError(what);
	}
}
