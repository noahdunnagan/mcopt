package mcopt.metal.absorb.badoptimizations.mixin;

import java.util.List;
import net.minecraft.client.Minecraft;
import net.minecraft.client.gui.components.toasts.ToastManager;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

/**
 * -Dmcopt.absorb.badoptimizations=true: ToastManager.extractRenderState reads the HUD visibility, guiWidth and the music
 * toast option and iterates the visible list every frame. With no visible toast and the music toast option off (its
 * default), the method draws nothing, so that frame is returned at the top. Only extraction is skipped:
 * ToastManager.update(), which ages and promotes the queued toasts, runs elsewhere and is untouched. With the music
 * toast enabled the fast path stays out of the way (it cannot tell whether the now-playing toast is active without the
 * private field), so the vanilla path runs.
 */
@Mixin(ToastManager.class)
abstract class ToastManagerMixin {
	@Shadow @Final private List<?> visibleToasts;
	@Shadow @Final private Minecraft minecraft;

	@Inject(method = "extractRenderState", at = @At("HEAD"), cancellable = true)
	private void mcopt$skipWithoutToasts(CallbackInfo ci) {
		if (this.visibleToasts.isEmpty() && !this.minecraft.options.musicToast().get().renderToast()) ci.cancel();
	}
}
