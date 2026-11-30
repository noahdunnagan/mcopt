package mcopt.metal.absorb.ferritecore.mixin;

import java.util.stream.IntStream;
import java.util.stream.Stream;
import mcopt.metal.absorb.ferritecore.FastMap;
import mcopt.metal.absorb.ferritecore.FastMapState;
import net.minecraft.world.level.block.state.StateHolder;
import net.minecraft.world.level.block.state.properties.Property;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Mutable;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.Unique;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

/**
 * -Dmcopt.absorb.ferritecore=true: a state that has a {@link FastMap} answers {@code setValue} with index arithmetic and reads
 * its property values from the shared table; {@code propertyValues} is nulled, so the array starts out of the heap. States
 * without a map (singleton/single-property definitions, or a definition whose states are not the full cartesian product) fall
 * through to the untouched vanilla code, and the array stays for them. See docs/absorb/ferritecore.md.
 */
@Mixin(StateHolder.class)
abstract class StateHolderMixin<O, S> implements FastMapState {
	@Shadow @Final private Property<?>[] propertyKeys;
	@Shadow @Final @Mutable private Comparable<?>[] propertyValues;
	/** Left null for attached states: vanilla only reads it in {@code setValueInternal}, which is handled below.
	 *  Its descriptor is {@code Object[][]} (the type variable S in StateHolder is unbounded), hence the raw type. */
	@Shadow private Object[][] neighbors;
	@Shadow @Final protected O owner;

	@Unique private FastMap<S> mcopt$fastMap;
	@Unique private int mcopt$fastIndex = -1;

	@Override
	public void mcopt$attach(FastMap<?> map, int index) {
		this.mcopt$fastIndex = index;
		this.mcopt$fastMap = (FastMap<S>) map;
		this.propertyValues = null;
		this.neighbors = null;
	}

	// require = 1: the three injections are one mechanism (the arrays are gone, so a missing read override would NPE); fail at
	// launch with a mixin error instead of in game. The config's defaultRequire stays 0 for the rest of the absorb package.
	@Inject(method = "setValueInternal", at = @At("HEAD"), cancellable = true, require = 1)
	private <T extends Comparable<T>, V extends T> void mcopt$setValue(Property<T> property, int propertyIndex, V value,
			CallbackInfoReturnable<S> cir) {
		FastMap<S> map = this.mcopt$fastMap;
		if (map == null) return;
		int valueIndex = property.getInternalIndex(value);
		if (valueIndex < 0) {
			throw new IllegalArgumentException(
					"Cannot set property " + property + " to " + value + " on " + this.owner + ", it is not an allowed value");
		}
		cir.setReturnValue(map.state(map.replace(this.mcopt$fastIndex, propertyIndex, valueIndex)));
	}

	@Inject(method = "getNullableValue", at = @At("HEAD"), cancellable = true, require = 1)
	private <T extends Comparable<T>> void mcopt$getNullableValue(Property<T> property, CallbackInfoReturnable<T> cir) {
		FastMap<S> map = this.mcopt$fastMap;
		if (map == null) return;
		int propertyIndex = this.mcopt$propertyIndex(property);
		if (propertyIndex < 0) {
			cir.setReturnValue(null);
			return;
		}
		cir.setReturnValue(property.getValueClass().cast(map.value(this.mcopt$fastIndex, propertyIndex)));
	}

	@Inject(method = "getValues", at = @At("HEAD"), cancellable = true, require = 1)
	private void mcopt$getValues(CallbackInfoReturnable<Stream<Property.Value<?>>> cir) {
		FastMap<S> map = this.mcopt$fastMap;
		if (map == null) return;
		Property<?>[] keys = this.propertyKeys;
		int stateIndex = this.mcopt$fastIndex;
		cir.setReturnValue(IntStream.range(0, keys.length)
				.mapToObj(i -> FastMap.propertyValue(keys[i], map.value(stateIndex, i))));
	}

	@Unique
	private int mcopt$propertyIndex(Property<?> property) {
		Property<?>[] keys = this.propertyKeys;
		for (int i = 0; i < keys.length; i++) {
			if (keys[i] == property) return i;
		}
		return -1;
	}
}