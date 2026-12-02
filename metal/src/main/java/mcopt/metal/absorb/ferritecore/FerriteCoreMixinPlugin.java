package mcopt.metal.absorb.ferritecore;

import java.util.List;
import java.util.Set;
import net.fabricmc.loader.api.FabricLoader;
import org.objectweb.asm.tree.ClassNode;
import org.spongepowered.asm.mixin.extensibility.IMixinConfigPlugin;
import org.spongepowered.asm.mixin.extensibility.IMixinInfo;

/**
 * -Dmcopt.absorb.ferritecore=true (off by default) turns on mcopt's version of FerriteCore's state map: each
 * {@code StateDefinition} keeps one shared table and every state only its flat index, so the per-state
 * {@code Comparable[] propertyValues} and {@code StateHolder[][] neighbors} arrays are gone and {@code setValue} becomes index
 * arithmetic (see docs/absorb/ferritecore.md).
 * <p>
 * Applies only when the flag is on and the {@code ferritecore} mod is not loaded: with it loaded, its FastMap owns the same
 * fields and both mixins on {@code StateHolder} cannot be right. Client only: the config lists these mixins under "client".
 */
public final class FerriteCoreMixinPlugin implements IMixinConfigPlugin {
	private boolean on;

	@Override
	public void onLoad(String mixinPackage) {
		mcopt.metal.Profile.apply(); // before any flag is read
		on = Boolean.getBoolean("mcopt.absorb.ferritecore");
		if (!on) return;
		if (FabricLoader.getInstance().isModLoaded("ferritecore")) {
			on = false;
			System.out.println("mcopt-ferritecore: not applied: the ferritecore mod is loaded (it owns the same state map)");
			return;
		}
		System.out.println("mcopt-ferritecore: block/fluid state maps are shared (-Dmcopt.absorb.ferritecore=false turns it off)");
	}

	@Override
	public boolean shouldApplyMixin(String targetClassName, String mixinClassName) {
		return on;
	}

	@Override public String getRefMapperConfig() { return null; }
	@Override public void acceptTargets(Set<String> myTargets, Set<String> otherTargets) { }
	@Override public List<String> getMixins() { return null; }
	@Override public void preApply(String targetClassName, ClassNode targetClass, String mixinClassName, IMixinInfo mixinInfo) { }
	@Override public void postApply(String targetClassName, ClassNode targetClass, String mixinClassName, IMixinInfo mixinInfo) { }
}
