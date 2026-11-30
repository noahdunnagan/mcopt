package mcopt.metal.absorb.badoptimizations.mixin;

import net.minecraft.client.player.AbstractClientPlayer;
import net.minecraft.world.entity.player.Player;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

/**
 * -Dmcopt.absorb.badoptimizations=true: when the player sets FOV Effects to 0% (fovEffectScale = 0), Camera.tickFov
 * still calls getFieldOfViewModifier every frame, which reads the movement-speed attribute and the using-item stack
 * only to interpolate the result back to exactly 1.0. The result in that case is 1.0, except a first-person spyglass,
 * which vanilla returns as 0.1 before the interpolation. This fast path returns those two values directly; with any
 * other effect scale it does nothing.
 */
@Mixin(AbstractClientPlayer.class)
abstract class AbstractClientPlayerMixin {
	@Inject(method = "getFieldOfViewModifier", at = @At("HEAD"), cancellable = true)
	private void mcopt$skipWhenFovEffectsOff(boolean firstPerson, float effectScale, CallbackInfoReturnable<Float> cir) {
		if (effectScale == 0.0F) {
			cir.setReturnValue(firstPerson && ((Player) (Object) this).isScoping() ? 0.1F : 1.0F);
		}
	}
}
