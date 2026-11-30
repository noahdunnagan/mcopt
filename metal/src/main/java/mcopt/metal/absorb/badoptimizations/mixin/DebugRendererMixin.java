package mcopt.metal.absorb.badoptimizations.mixin;

import java.util.List;
import net.minecraft.client.Minecraft;
import net.minecraft.client.renderer.debug.DebugRenderer;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

/**
 * -Dmcopt.absorb.badoptimizations=true: with no debug renderer enabled (the normal case, F3 overlay closed),
 * DebugRenderer.emitGizmos still calls Minecraft.getInstance(), creates a DebugValueAccess per frame
 * (ClientDebugSubscriber.createDebugValueAccess allocates an anonymous class) and iterates an empty list. Here the
 * version check that enables a renderer from the F3 customizer runs first, and the frame is left before that work.
 * Unlike a plain HEAD cancel, the check is kept, so enabling a renderer mid-game still takes effect on the next frame.
 */
@Mixin(DebugRenderer.class)
abstract class DebugRendererMixin {
	@Shadow @Final private List<DebugRenderer.SimpleDebugRenderer> renderers;
	@Shadow private long lastDebugEntriesVersion;
	@Shadow public abstract void refreshRendererList();

	@Inject(method = "emitGizmos", at = @At("HEAD"), cancellable = true)
	private void mcopt$skipWithoutRenderers(CallbackInfo ci) {
		Minecraft minecraft = Minecraft.getInstance();
		long version = minecraft.debugEntries.getCurrentlyEnabledVersion();
		if (version != this.lastDebugEntriesVersion) {
			// vanilla refreshes its renderer list exactly here; doing it first keeps the fast path from missing a
			// renderer that was enabled while the list was empty
			this.lastDebugEntriesVersion = version;
			this.refreshRendererList();
		}
		if (this.renderers.isEmpty()) ci.cancel();
	}
}
