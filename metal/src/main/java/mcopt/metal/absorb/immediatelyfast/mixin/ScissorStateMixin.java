package mcopt.metal.absorb.immediatelyfast.mixin;

import com.mojang.blaze3d.systems.ScissorState;
import java.util.Objects;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;

/**
 * ImmediatelyFast's enhanced_batching, half two, and the vanilla bug it works around: RenderType.prepare() snapshots the
 * current scissor into a fresh ScissorState and PreparedRenderType is a record over that snapshot, but ScissorState keeps
 * identity equality, so two prepares of the same render type never compare equal and
 * RenderTypeFeatureRenderer$Group.drawRenderTypes.indexOf() always misses. Value equality here is what lets the reorderable
 * groups above merge: pipeline, oit set, dynamic transform, scissor and textures are the whole record.
 */
@Mixin(ScissorState.class)
abstract class ScissorStateMixin {
	@Shadow private boolean enabled;
	@Shadow private int x;
	@Shadow private int y;
	@Shadow private int width;
	@Shadow private int height;

	@Override
	public boolean equals(Object o) {
		if (this == o) return true;
		if (!(o instanceof ScissorState that)) return false;
		return this.enabled == that.enabled() && this.x == that.x() && this.y == that.y()
			&& this.width == that.width() && this.height == that.height();
	}

	@Override
	public int hashCode() {
		return Objects.hash(this.enabled, this.x, this.y, this.width, this.height);
	}
}
