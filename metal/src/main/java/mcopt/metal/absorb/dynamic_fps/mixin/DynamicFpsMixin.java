package mcopt.metal.absorb.dynamic_fps.mixin;

import com.mojang.blaze3d.platform.FramerateLimitTracker;
import mcopt.metal.absorb.dynamic_fps.DynamicFps;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

/**
 * The one place the game decides its frame rate each frame: Minecraft stores getFramerateLimit() in the frame's render
 * state and later gives it to FramerateLimiter.limitDisplayFPS (see DynamicFps). Injecting at RETURN stacks with the
 * other mcopt min()s on the same method (EdgeCap, LoadingFps) whichever order they run in.
 */
@Mixin(FramerateLimitTracker.class)
abstract class DynamicFpsMixin {
	/** The game's input hook, also what feeds its own inactivity option: any key press or mouse action is activity. */
	@Inject(method = "onInputReceived", at = @At("HEAD"))
	private void mcopt$input(CallbackInfo ci) {
		DynamicFps.onInput();
	}

	@Inject(method = "getFramerateLimit", at = @At("RETURN"), cancellable = true)
	private void mcopt$dynamicFps(CallbackInfoReturnable<Integer> cir) {
		int limit = cir.getReturnValueI(), capped = DynamicFps.limit(limit);
		if (capped != limit) cir.setReturnValue(capped);
	}
}
