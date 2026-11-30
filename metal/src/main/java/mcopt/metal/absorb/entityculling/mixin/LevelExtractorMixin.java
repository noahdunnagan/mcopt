package mcopt.metal.absorb.entityculling.mixin;

import mcopt.metal.absorb.entityculling.EntityCulling;
import net.minecraft.client.Camera;
import net.minecraft.client.DeltaTracker;
import net.minecraft.client.renderer.extract.LevelExtractor;
import net.minecraft.client.renderer.state.level.LevelRenderState;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

/**
 * -Dmcopt.absorb.entityculling: the frame's lifecycle for EntityCulling, and the frustum vanilla extracts this frame's entity and
 * block entity render states with (the camera's own; LevelExtractor reads the same one a few instructions after this hook, and
 * vanilla's applyFrustum only runs on frames where the view turned, so it is not the place to take it from).
 */
@Mixin(LevelExtractor.class)
abstract class LevelExtractorMixin {
	@Shadow
	@Final
	private LevelRenderState levelRenderState;

	@Inject(method = "extract", at = @At("HEAD"))
	private void mcopt$beginFrame(DeltaTracker delta, Camera camera, float partialTick, CallbackInfo ci) {
		EntityCulling.beginFrame(camera);
	}

	@Inject(method = "extract", at = @At("RETURN"))
	private void mcopt$endFrame(DeltaTracker delta, Camera camera, float partialTick, CallbackInfo ci) {
		EntityCulling.endFrame(this.levelRenderState);
	}
}
