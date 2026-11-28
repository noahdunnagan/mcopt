package mcopt.metal.mixin.ownmesh;

import java.util.List;
import java.util.Set;
import net.fabricmc.loader.api.FabricLoader;
import org.objectweb.asm.tree.ClassNode;
import org.spongepowered.asm.mixin.extensibility.IMixinConfigPlugin;
import org.spongepowered.asm.mixin.extensibility.IMixinInfo;

/**
 * Our own mesher's mixins apply only with -Dmcopt.own=true, on the Metal backend, without Sodium, and with
 * -Dmcopt.own.mesh=true|verify or -Dmcopt.own.mesh.stats=true. Otherwise the game is byte-for-byte what it is without them.
 */
public final class OwnMeshMixinPlugin implements IMixinConfigPlugin {
	static {
		mcopt.metal.Profile.apply(); // before any flag is read
	}

	private static final String MODE = System.getProperty("mcopt.own.mesh", "false");
	private static final boolean MESH = "true".equals(MODE) || "verify".equals(MODE);
	private static final boolean ENABLED = Boolean.getBoolean("mcopt.own") && mcopt.metal.Profile.metalRendererEnabled()
		&& !FabricLoader.getInstance().isModLoaded("sodium")
		&& (MESH || Boolean.getBoolean("mcopt.own.mesh.stats"));

	@Override
	public void onLoad(String mixinPackage) {
	}

	@Override
	public String getRefMapperConfig() {
		return null;
	}

	@Override
	public boolean shouldApplyMixin(String targetClassName, String mixinClassName) {
		if (!ENABLED) return false;
		// the holder mixins only carry our quads: needed only when our mesher feeds the arena
		boolean region = Boolean.getBoolean("mcopt.own.mesh.region");
		if (mixinClassName.endsWith("LighterCacheMixin")) return region;
		boolean frapiRegion = region && Boolean.getBoolean("mcopt.own.mesh.frapiRegion");
		if (mixinClassName.endsWith("RegionStateMixin")) return frapiRegion;
		if (mixinClassName.endsWith("RegionAccessMixin") || mixinClassName.endsWith("SectionCopyMixin")) return region && (Boolean.getBoolean("mcopt.own.mesh.prefill") || frapiRegion);
		if (mixinClassName.endsWith("TintMixin")) return region && Boolean.getBoolean("mcopt.own.mesh.tint");
		return mixinClassName.endsWith("CompilerMixin") || "true".equals(MODE);
	}

	@Override
	public void acceptTargets(Set<String> myTargets, Set<String> otherTargets) {
	}

	@Override
	public List<String> getMixins() {
		return null;
	}

	@Override
	public void preApply(String targetClassName, ClassNode targetClass, String mixinClassName, IMixinInfo mixinInfo) {
	}

	@Override
	public void postApply(String targetClassName, ClassNode targetClass, String mixinClassName, IMixinInfo mixinInfo) {
	}
}
