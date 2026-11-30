package mcopt.metal.absorb.ferritecore;

/** Implemented by {@code StateHolder} through its mixin: points one state at its definition's shared {@link FastMap}. */
public interface FastMapState {
	void mcopt$attach(FastMap<?> map, int index);
}
