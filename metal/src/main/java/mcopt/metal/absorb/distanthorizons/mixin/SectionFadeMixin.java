package mcopt.metal.absorb.distanthorizons.mixin;

import mcopt.metal.absorb.distanthorizons.DistantHorizonsAbsorb;
import net.minecraft.client.renderer.GameRenderer;
import net.minecraft.client.renderer.state.GameRenderState;
import net.minecraft.client.renderer.state.OptionsRenderState;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

/**
 * Distant Horizons' chunk fade-in rule (see DistantHorizonsAbsorb): the fade duration in the options render state is
 * zeroed at the end of GameRenderer.extractOptions, right after the game filled it from the player's option, and only
 * while the far terrain draws. That one object is GameRenderState.optionsRenderState, the one LevelRenderer holds
 * (LevelRenderer.optionsRenderState == gameRenderer.gameRenderState.optionsRenderState) and reads to give every chunk
 * section its fade, so vanilla's renderer, ours and Sodium's all see 0 for the frame; the player's options.txt is never
 * written and a level without far terrain keeps the fade.
 */
@Mixin(GameRenderer.class)
abstract class SectionFadeMixin {
	@Shadow
	@Final
	private GameRenderState gameRenderState;

	@Inject(method = "extractOptions", at = @At("RETURN"))
	private void mcopt$absorbSectionFade(CallbackInfo ci) {
		OptionsRenderState state = this.gameRenderState.optionsRenderState;
		state.chunkSectionFadeInTime = DistantHorizonsAbsorb.sectionFade(state.chunkSectionFadeInTime);
	}
}
