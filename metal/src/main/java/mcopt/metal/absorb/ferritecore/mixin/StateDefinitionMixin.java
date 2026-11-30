package mcopt.metal.absorb.ferritecore.mixin;

import com.google.common.collect.ImmutableList;
import java.util.Map;
import java.util.function.Function;
import mcopt.metal.absorb.ferritecore.FastMap;
import net.minecraft.world.level.block.state.StateDefinition;
import net.minecraft.world.level.block.state.StateHolder;
import net.minecraft.world.level.block.state.properties.Property;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

/**
 * -Dmcopt.absorb.ferritecore=true: after a definition has built its states (vanilla builds the neighbour tables here, so the
 * arrays exist by now), replace them with one shared {@link FastMap} per definition. Attaching here covers every block and fluid
 * definition, singleton/single-property ones included, because they all go through this constructor.
 */
@Mixin(StateDefinition.class)
abstract class StateDefinitionMixin<O, S extends StateHolder<O, S>> {
	@Shadow @Final private ImmutableList<S> states;

	@Inject(method = "<init>", at = @At("TAIL"), require = 1)
	private void mcopt$attachFastMap(Function<O, S> factory, O owner, StateDefinition.Factory<O, S> stateFactory,
			Map<String, Property<?>> properties, CallbackInfo ci) {
		FastMap.attach(this.states);
	}
}