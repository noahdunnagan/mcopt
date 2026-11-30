package mcopt.metal.absorb.immediatelyfast.mixin;

import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.ModifyVariable;

/**
 * ImmediatelyFast's enhanced_batching, half one: every feature-renderer Group becomes reorderable, so draws of the same
 * prepared render type merge even when they are not consecutive. Vanilla already passes canReorder = !strictlyOrdered
 * (RenderTypeFeatureRenderer.prepareGroup); the groups of the strictly ordered (translucent) phase get the merge too, exactly
 * as the original mod does. Opt-in through -Dmcopt.absorb.immediatelyfast=true.
 */
@Mixin(targets = "net.minecraft.client.renderer.feature.RenderTypeFeatureRenderer$Group")
abstract class RenderTypeGroupMixin {
	@ModifyVariable(method = "<init>", at = @At("HEAD"), argsOnly = true, name = "canReorder")
	private static boolean mcopt$reorderEveryGroup(boolean canReorder) {
		return true;
	}
}
