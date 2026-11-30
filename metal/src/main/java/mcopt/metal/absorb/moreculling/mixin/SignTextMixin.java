package mcopt.metal.absorb.moreculling.mixin;

import com.llamalad7.mixinextras.injector.wrapoperation.Operation;
import com.llamalad7.mixinextras.injector.wrapoperation.WrapOperation;
import mcopt.metal.absorb.moreculling.MoreCulling;
import net.minecraft.client.renderer.blockentity.AbstractSignRenderer;
import net.minecraft.world.level.block.entity.SignBlockEntity;
import net.minecraft.world.level.block.entity.SignText;
import net.minecraft.world.level.block.entity.SignTextSlot;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;

/**
 * -Dmcopt.absorb.moreculling=true: a sign's text is a flat single-sided font, so of its front and back texts only the one
 * facing the camera can ever be read. extractRenderState is where vanilla reads both out of the block entity into the
 * render state; a null there means the submit skips that text entirely (it tests frontText/backText for null), so the
 * font geometry, the glyph quads and their upload are never made for the side facing away (see MoreCulling.signTextVisible).
 * The sign's own model, its glowing-text outline and both texts' data are untouched.
 */
@Mixin(AbstractSignRenderer.class)
abstract class SignTextMixin {
	@WrapOperation(
		method = "extractRenderState(Lnet/minecraft/world/level/block/entity/SignBlockEntity;Lnet/minecraft/client/renderer/blockentity/state/SignRenderState;FLnet/minecraft/world/phys/Vec3;Lnet/minecraft/client/renderer/feature/ModelFeatureRenderer$CrumblingOverlay;)V",
		at = @At(value = "INVOKE", target = "Lnet/minecraft/world/level/block/entity/SignBlockEntity;getText(Lnet/minecraft/world/level/block/entity/SignTextSlot;)Lnet/minecraft/world/level/block/entity/SignText;"))
	private SignText mcopt$cullTextFacingAway(SignBlockEntity sign, SignTextSlot slot, Operation<SignText> original) {
		return MoreCulling.signTextVisible(sign, slot == SignTextSlot.FRONT) ? original.call(sign, slot) : null;
	}
}
