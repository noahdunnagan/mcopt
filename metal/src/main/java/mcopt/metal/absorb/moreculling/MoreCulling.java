package mcopt.metal.absorb.moreculling;

import net.minecraft.client.Minecraft;
import net.minecraft.client.multiplayer.ClientLevel;
import net.minecraft.client.renderer.culling.Frustum;
import net.minecraft.core.BlockPos;
import net.minecraft.core.Direction;
import net.minecraft.world.level.block.entity.SignBlockEntity;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.level.block.state.properties.BlockStateProperties;
import net.minecraft.world.level.levelgen.Heightmap;
import net.minecraft.world.phys.AABB;
import net.minecraft.world.phys.Vec3;

/**
 * -Dmcopt.absorb.moreculling=true (off by default; the mixins apply only with the flag and without MoreCulling installed,
 * see {@link MoreCullingMixinPlugin}): the two things MoreCulling culls that our own renderer does not draw itself, and
 * that are exact rather than a rendering trade-off. Both go through vanilla's own data, so they cannot disagree with the
 * picture: a rain column the camera's cull frustum does not contain, and sign text whose flat font faces the other way.
 *
 * <p>What this does not absorb is listed in docs/absorb/moreculling.md (blockstate/model face culling, leaves, item
 * frames, paintings, maps): those either change the picture or need MoreCulling's whole model-load and render-state
 * extension machinery.
 */
public final class MoreCulling {
	private MoreCulling() {
	}

	/**
	 * Is the rain/snow column at this position inside the camera's cull frustum? Vanilla's
	 * {@code WeatherEffectRenderer.extractRenderState} walks every column within {@code Options.weatherRadius} (10 chunks
	 * by default) and only then asks the level whether it rains there; a column outside the frustum cannot be drawn, so
	 * not asking skips the biome precipitation lookup and the whole column's geometry for it. The box is the column's
	 * true extent: the heightmap surface up to the top of the level (what the renderer's own columns span). A null
	 * frustum (no frame yet) keeps vanilla's answer.
	 */
	public static boolean rainColumnVisible(ClientLevel level, BlockPos pos) {
		Frustum frustum = frustum();
		if (frustum == null) return true;
		int x = pos.getX(), z = pos.getZ();
		return frustum.isVisible(new AABB(x, level.getHeight(Heightmap.Types.MOTION_BLOCKING, x, z), z, x + 1, level.getHeight(), z + 1));
	}

	/**
	 * Can the camera see the front (or back) text of this sign? A sign's text is a flat single-sided font, so one of its
	 * two texts always faces away and the render state's other text is nulled before anything is submitted (the submit
	 * skips a null text). {@link SignSide} has the geometry. Signs without either the wall or the ground property are not
	 * signs this understands, and are left alone.
	 */
	public static boolean signTextVisible(SignBlockEntity sign, boolean front) {
		Vec3 camera = Minecraft.getInstance().gameRenderer.mainCamera().position();
		BlockPos pos = sign.getBlockPos();
		double dx = camera.x - (pos.getX() + 0.5), dz = camera.z - (pos.getZ() + 0.5); // camera minus the sign's centre, x/z
		BlockState state = sign.getBlockState();
		if (state.hasProperty(BlockStateProperties.HORIZONTAL_FACING)) {
			Direction facing = state.getValue(BlockStateProperties.HORIZONTAL_FACING);
			return front == SignSide.wallFront(dx, dz, facing.getStepX(), facing.getStepZ());
		}
		if (state.hasProperty(BlockStateProperties.ROTATION_16)) {
			return front == SignSide.groundFront(dx, dz, state.getValue(BlockStateProperties.ROTATION_16));
		}
		return true;
	}

	/** The cull frustum of this frame's 3D camera (Camera.update prepares it before the level extract), or null. */
	private static Frustum frustum() {
		return Minecraft.getInstance().gameRenderer.mainCamera().getCullFrustum();
	}
}
