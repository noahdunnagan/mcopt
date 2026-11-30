package mcopt.metal.absorb.moreculling.mixin;

import com.llamalad7.mixinextras.injector.wrapoperation.Operation;
import com.llamalad7.mixinextras.injector.wrapoperation.WrapOperation;
import mcopt.metal.absorb.moreculling.MoreCulling;
import net.minecraft.client.multiplayer.ClientLevel;
import net.minecraft.client.renderer.WeatherEffectRenderer;
import net.minecraft.core.BlockPos;
import net.minecraft.world.level.biome.Biome;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;

/**
 * -Dmcopt.absorb.moreculling=true: in WeatherEffectRenderer.extractRenderState the per-column precipitation is what
 * decides whether a column gets geometry and light at all, so answering NONE for a column outside the cull frustum skips
 * its biome lookup and its whole vertex build (see MoreCulling.rainColumnVisible). The renderer itself, its vertex buffer
 * and the translucency pass are untouched: only columns that could not be drawn are dropped, and the frustum is the same
 * one vanilla culled the frame's sections and entities with, so the picture does not change.
 */
@Mixin(WeatherEffectRenderer.class)
abstract class WeatherRainMixin {
	@WrapOperation(
		method = "extractRenderState",
		at = @At(value = "INVOKE", target = "Lnet/minecraft/client/multiplayer/ClientLevel;getPrecipitationAt(Lnet/minecraft/core/BlockPos;)Lnet/minecraft/world/level/biome/Biome$Precipitation;"))
	private Biome.Precipitation mcopt$rainColumnInFrustum(ClientLevel level, BlockPos pos, Operation<Biome.Precipitation> original) {
		return MoreCulling.rainColumnVisible(level, pos) ? original.call(level, pos) : Biome.Precipitation.NONE;
	}
}
