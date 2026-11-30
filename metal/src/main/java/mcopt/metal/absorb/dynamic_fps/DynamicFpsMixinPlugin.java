package mcopt.metal.absorb.dynamic_fps;

import java.util.List;
import java.util.Set;
import mcopt.metal.Profile;
import net.fabricmc.api.EnvType;
import net.fabricmc.loader.api.FabricLoader;
import org.objectweb.asm.tree.ClassNode;
import org.spongepowered.asm.mixin.extensibility.IMixinConfigPlugin;
import org.spongepowered.asm.mixin.extensibility.IMixinInfo;

/**
 * Applies the dynamic_fps mixin only on the client, only with -Dmcopt.absorb.dynamic_fps=true (or the same key in
 * config/mcopt.properties, via Profile), and only when the original Dynamic FPS mod is absent: with both installed the
 * original owns the behaviour, and our mixin would only be a second min() on top of it.
 */
public final class DynamicFpsMixinPlugin implements IMixinConfigPlugin {
	private static final boolean ELIGIBLE = eligible();

	private static boolean eligible() {
		Profile.apply(); // before the flag is read: a profile or config/mcopt.properties may set it
		if (!Boolean.parseBoolean(System.getProperty("mcopt.absorb.dynamic_fps", "false"))) return false;
		try {
			FabricLoader loader = FabricLoader.getInstance();
			if (loader.getEnvironmentType() != EnvType.CLIENT) return false;
			if (loader.isModLoaded("dynamic_fps")) {
				System.out.println("[mcopt] absorb: dynamic_fps is installed, mcopt's dynamic_fps stays off");
				return false;
			}
			return true;
		} catch (Throwable t) {
			return false;
		}
	}

	@Override public void onLoad(String mixinPackage) { }
	@Override public String getRefMapperConfig() { return null; }
	@Override public boolean shouldApplyMixin(String targetClassName, String mixinClassName) { return ELIGIBLE; }
	@Override public void acceptTargets(Set<String> myTargets, Set<String> otherTargets) { }
	@Override public List<String> getMixins() { return null; }
	@Override public void preApply(String targetClassName, ClassNode targetClass, String mixinClassName, IMixinInfo mixinInfo) { }
	@Override public void postApply(String targetClassName, ClassNode targetClass, String mixinClassName, IMixinInfo mixinInfo) { }
}
