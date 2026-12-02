package mcopt.metal.absorb.ferritecore;

/**
 * Flat mixed-radix index of one {@code StateDefinition}: a state is one int, the sum of its internal value indices times a
 * per-property factor. Pure integer math on purpose, so {@link #main} can check it without a Minecraft runtime.
 */
public final class FastMapIndex {
	private final int[] sizes;
	private final int[] factors;

	public FastMapIndex(int[] sizes) {
		this.sizes = sizes;
		this.factors = new int[sizes.length];
		int factor = 1;
		for (int i = 0; i < sizes.length; i++) {
			if (sizes[i] <= 0) throw new IllegalArgumentException("property " + i + " has no values");
			this.factors[i] = factor;
			factor *= sizes[i];
		}
	}

	public int of(int[] valueIndices) {
		int index = 0;
		for (int i = 0; i < valueIndices.length; i++) index += valueIndices[i] * this.factors[i];
		return index;
	}

	public int valueAt(int stateIndex, int propertyIndex) {
		return stateIndex / this.factors[propertyIndex] % this.sizes[propertyIndex];
	}

	public int replace(int stateIndex, int propertyIndex, int valueIndex) {
		if (valueIndex < 0 || valueIndex >= this.sizes[propertyIndex]) {
			throw new IllegalArgumentException("value " + valueIndex + " is not one of property " + propertyIndex);
		}
		return stateIndex + (valueIndex - valueAt(stateIndex, propertyIndex)) * this.factors[propertyIndex];
	}

	/** Product of the value counts, or -1 when it does not fit in an int: that definition stays vanilla. */
	public static long product(int[] sizes) {
		long product = 1;
		for (int size : sizes) {
			product *= size;
			if (product > Integer.MAX_VALUE) return -1;
		}
		return product;
	}

	/**
	 * Self-check for the index math (the only part of the absorption a wrong bit would corrupt silently: it decides which
	 * state {@code setValue} returns). Runs without Minecraft:
	 * {@code java -cp metal/build/classes/java/main mcopt.metal.absorb.ferritecore.FastMapIndex}.
	 */
	public static void main(String[] args) {
		int[] sizes = {4, 2, 5, 2};
		FastMapIndex index = new FastMapIndex(sizes);
		int total = (int) product(sizes);
		int[] values = new int[sizes.length];
		for (int i = 0; i < total; i++) {
			int rest = i;
			for (int p = 0; p < sizes.length; p++) {
				values[p] = rest % sizes[p];
				rest /= sizes[p];
			}
			check(index.of(values) == i, "index round-trip " + i);
			for (int p = 0; p < sizes.length; p++) {
				check(index.valueAt(i, p) == values[p], "valueAt " + i + "/" + p);
				for (int v = 0; v < sizes[p]; v++) {
					int[] expected = values.clone();
					expected[p] = v;
					check(index.replace(i, p, v) == index.of(expected), "replace " + i + "/" + p + "=" + v);
				}
			}
		}
		check(product(new int[] {1, 2, 3}) == 6, "product");
		check(product(new int[] {1 << 30, 1 << 30}) == -1, "product overflow");
		System.out.println("mcopt-ferritecore: FastMapIndex self-check ok (" + total + " states)");
	}

	private static void check(boolean ok, String what) {
		if (!ok) throw new AssertionError("FastMapIndex: " + what);
	}
}