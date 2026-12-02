package mcopt.metal.absorb.entityculling.mixin;

import mcopt.metal.absorb.entityculling.EntityCulling;
import net.minecraft.client.renderer.blockentity.BlockEntityRenderDispatcher;
import net.minecraft.client.renderer.blockentity.state.BlockEntityRenderState;
import net.minecraft.client.renderer.feature.ModelFeatureRenderer;
import net.minecraft.world.level.block.entity.BlockEntity;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

/**
 * -Dmcopt.absorb.entityculling: a block entity vanilla would extract this frame (its section is in the visible list) is skipped when
 * its own box is off screen or behind solid blocks. Null is what vanilla returns for a block entity it does not extract, and the
 * only caller (LevelExtractor.extractVisibleBlockEntities) adds the result to its list only when it is not null.
 */
@Mixin(BlockEntityRenderDispatcher.class)
abstract class BlockEntityExtractMixin {
	@Inject(method = "tryExtractRenderState", at = @At("HEAD"), cancellable = true)
	private void mcopt$cull(BlockEntity blockEntity, float partialTicks, ModelFeatureRenderer.CrumblingOverlay crumblingOverlay, boolean isGloballyRendered,
		CallbackInfoReturnable<BlockEntityRenderState> cir) {
		if (EntityCulling.cullBlockEntity(blockEntity, isGloballyRendered)) cir.setReturnValue(null);
	}
}
