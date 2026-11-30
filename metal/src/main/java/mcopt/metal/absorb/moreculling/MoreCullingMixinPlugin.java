package mcopt.metal.absorb.moreculling;

import java.util.List;
import java.util.Set;
import mcopt.metal.Profile;
import net.fabricmc.api.EnvType;
import net.fabricmc.loader.api.FabricLoader;
import org.objectweb.asm.tree.ClassNode;
import org.spongepowered.asm.mixin.extensibility.IMixinConfigPlugin;
import org.spongepowered.asm.mixin.extensibility.IMixinInfo;

/**
 * Applies mcopt's MoreCulling mixins only on the client, only with -Dmcopt.absorb.moreculling=true (or the same key in
 * config/mcopt.properties, via Profile), and only when the original MoreCulling is absent: with both installed the
 * original owns the culling and ours would only repeat it.
 */
public final class MoreCullingMixinPlugin implements IMixinConfigPlugin {
	private static final boolean ELIGIBLE = eligible();

	private static boolean eligible() {
		Profile.apply(); // before the flag is read: a profile or config/mcopt.properties may set it
		if (!Boolean.parseBoolean(System.getProperty("mcopt.absorb.moreculling", "false"))) return false;
		try {
			FabricLoader loader = FabricLoader.getInstance();
			if (loader.getEnvironmentType() != EnvType.CLIENT) return false;
			if (loader.isModLoaded("moreculling")) {
				System.out.println("[mcopt] absorb: moreculling is installed, mcopt's moreculling stays off");
				return false;
			}
			System.out.println("[mcopt] absorb: moreculling rain and sign-text culling on");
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
