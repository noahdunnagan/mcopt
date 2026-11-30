package mcopt.metal.absorb.c2me;

import java.util.List;
import java.util.Set;
import net.fabricmc.loader.api.FabricLoader;
import org.objectweb.asm.tree.ClassNode;
import org.spongepowered.asm.mixin.extensibility.IMixinConfigPlugin;
import org.spongepowered.asm.mixin.extensibility.IMixinInfo;

/**
 * -Dmcopt.absorb.c2me=true: the absorbed C2ME mixins apply. Client only (the config lists them under `client`), and only
 * when C2ME itself is not loaded: with `c2me` present the mod's own scheduling and chunk system is authoritative, and two
 * implementations of the same optimization must not run side by side. Without the flag the game is byte for byte what it
 * is without this config.
 */
public final class C2meMixinPlugin implements IMixinConfigPlugin {
	static {
		mcopt.metal.Profile.apply(); // before any flag is read
	}

	@Override public void onLoad(String mixinPackage) { }
	@Override public String getRefMapperConfig() { return null; }

	@Override
	public boolean shouldApplyMixin(String targetClassName, String mixinClassName) {
		if (!AbsorbC2me.ON) return false;
		if (FabricLoader.getInstance().isModLoaded("c2me")) {
			System.out.println("mcopt-absorb-c2me: " + mixinClassName + " not applied: c2me is loaded");
			return false;
		}
		return true;
	}

	@Override public void acceptTargets(Set<String> myTargets, Set<String> otherTargets) { }
	@Override public List<String> getMixins() { return null; }
	@Override public void preApply(String targetClassName, ClassNode targetClass, String mixinClassName, IMixinInfo mixinInfo) { }
	@Override public void postApply(String targetClassName, ClassNode targetClass, String mixinClassName, IMixinInfo mixinInfo) { }
}
