package mcopt.metal.mixin;

import com.mojang.renderpearl.api.device.GpuBackend;
import mcopt.metal.MetalBackend;
import mcopt.metal.Profile;
import net.minecraft.client.PreferredGraphicsApi;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

/** Keep Metal out for shader mods that require a specific game backend; otherwise Metal stays first. */
@Mixin(PreferredGraphicsApi.class)
abstract class PreferredGraphicsApiMixin {
	@Inject(method = "getBackendsToTry", at = @At("RETURN"), cancellable = true)
	private void mcopt$selectBackend(CallbackInfoReturnable<GpuBackend[]> cir) {
		Profile.apply();
		GpuBackend[] backends = cir.getReturnValue();
		switch (Profile.compatibilityBackend()) {
			case OPENGL -> {
				for (GpuBackend backend : backends) {
					if ("OpenGL".equalsIgnoreCase(backend.getName())) {
						// Iris can still issue GL calls after vanilla falls back to Vulkan; do not leave another backend to try.
						cir.setReturnValue(new GpuBackend[] {backend});
						return;
					}
				}
				throw new IllegalStateException("mcopt needs OpenGL for shader compatibility, but Minecraft supplied no OpenGL backend");
			}
			case VULKAN -> {
				for (int i = 0; i < backends.length; i++) {
					if ("Vulkan".equalsIgnoreCase(backends[i].getName())) {
						if (i > 0) {
							GpuBackend[] ordered = new GpuBackend[backends.length];
							ordered[0] = backends[i];
							System.arraycopy(backends, 0, ordered, 1, i);
							System.arraycopy(backends, i + 1, ordered, i + 1, backends.length - i - 1);
							cir.setReturnValue(ordered);
						}
						return;
					}
				}
				System.out.println("[mcopt] mcopt: Vulkan was requested by the shader mod, but Minecraft supplied no Vulkan backend; using Minecraft's backends without Metal");
				cir.setReturnValue(backends);
				return;
			}
			case NONE -> { }
		}
		if (!Boolean.parseBoolean(System.getProperty("mcopt.metal", "true"))) return;
		GpuBackend[] fallbacks = cir.getReturnValue();
		GpuBackend[] metalBackends = new GpuBackend[fallbacks.length + 1];
		metalBackends[0] = new MetalBackend();
		System.arraycopy(fallbacks, 0, metalBackends, 1, fallbacks.length);
		cir.setReturnValue(metalBackends);
	}
}
