package mcopt.metal.absorb.ferritecore;

import java.util.List;
import net.minecraft.world.level.block.state.StateHolder;
import net.minecraft.world.level.block.state.properties.Property;

/**
 * One shared state table per {@code StateDefinition}, the way FerriteCore replaces the per-state neighbour table: every state
 * keeps only a reference to this map and its flat index, and {@code setValue} becomes index arithmetic instead of a jagged
 * {@code StateHolder[][]} lookup. Reads ({@code getValue}, {@code getValues}) resolve through the same table.
 * <p>
 * Memory: vanilla gives every non-singleton state a {@code Comparable[] propertyValues} and (with two or more properties) its
 * own {@code StateHolder[][]} outer array; this class removes both and pays one {@code Object[]} slot per state instead.
 * Singleton and single-property definitions stay vanilla: their arrays are shared or too small to pay for a map.
 */
public final class FastMap<S> {
	private final Property<?>[] properties;
	private final FastMapIndex index;
	private final Object[] states;

	private FastMap(Property<?>[] properties, FastMapIndex index, Object[] states) {
		this.properties = properties;
		this.index = index;
		this.states = states;
	}

	/**
	 * Builds the table for one definition and points every state at it, or leaves the definition exactly as vanilla (nothing
	 * written) when it would not pay for itself or the states are not the full cartesian product of their property values.
	 * Like FerriteCore, a definition that is not what it looks like is kept as is rather than guessed at.
	 */
	public static <S extends StateHolder<?, S>> void attach(List<S> states) {
		int count = states.size();
		Property<?>[] properties = states.get(0).getProperties().toArray(new Property<?>[0]);
		if (properties.length < 2) return; // one property: vanilla already shares the neighbour table, nothing to remove
		int[] sizes = new int[properties.length];
		for (int i = 0; i < sizes.length; i++) sizes[i] = properties[i].getPossibleValues().size();
		if (FastMapIndex.product(sizes) != count) return;
		// Break-even with compressed oops: the map and its arrays cost ~160 + 4*count bytes; each state gives back two arrays of
		// 16 + 4*properties bytes and pays 8 bytes for the two fields the mixin adds. Small definitions keep their arrays.
		if ((long) count * (24L + 8L * properties.length) <= 160L + 4L * count) return;

		FastMapIndex index = new FastMapIndex(sizes);
		Object[] byIndex = new Object[count];
		int[] fastIndexes = new int[count];
		int[] values = new int[sizes.length];
		for (int k = 0; k < count; k++) {
			StateHolder<?, ?> state = states.get(k);
			for (int i = 0; i < properties.length; i++) {
				int valueIndex = internalIndex(properties[i], valueOf(state, properties[i]));
				if (valueIndex < 0) return;
				values[i] = valueIndex;
			}
			int stateIndex = index.of(values);
			if (byIndex[stateIndex] != null) return; // one state per combination it is not: leave it to vanilla
			byIndex[stateIndex] = state;
			fastIndexes[k] = stateIndex;
		}

		FastMap<S> map = new FastMap<>(properties, index, byIndex);
		for (int k = 0; k < count; k++) ((FastMapState) states.get(k)).mcopt$attach(map, fastIndexes[k]);
	}

	@SuppressWarnings("unchecked")
	public S state(int stateIndex) {
		return (S) this.states[stateIndex];
	}

	/** The value of one property in one state (a read of the old {@code propertyValues} array). */
	public Comparable<?> value(int stateIndex, int propertyIndex) {
		return (Comparable<?>) this.properties[propertyIndex].getPossibleValues().get(this.index.valueAt(stateIndex, propertyIndex));
	}

	/** The flat index after changing one property value (what {@code setValueInternal} used to look up in the neighbour table). */
	public int replace(int stateIndex, int propertyIndex, int valueIndex) {
		return this.index.replace(stateIndex, propertyIndex, valueIndex);
	}

	/** {@code new Property.Value(property, value)} without the generic dance; kept here so both callers share the cast. */
	@SuppressWarnings({"unchecked", "rawtypes"})
	public static Property.Value<?> propertyValue(Property<?> property, Comparable<?> value) {
		return ((Property) property).value((Comparable) value);
	}

	@SuppressWarnings({"unchecked", "rawtypes"})
	private static Comparable<?> valueOf(StateHolder<?, ?> state, Property<?> property) {
		return (Comparable<?>) ((StateHolder) state).getValue((Property) property);
	}

	@SuppressWarnings({"unchecked", "rawtypes"})
	private static int internalIndex(Property<?> property, Comparable<?> value) {
		return ((Property) property).getInternalIndex((Comparable) value);
	}
}