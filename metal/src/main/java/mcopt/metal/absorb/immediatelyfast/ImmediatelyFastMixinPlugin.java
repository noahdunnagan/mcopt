package mcopt.metal.absorb.immediatelyfast;

import java.util.List;
import java.util.Set;
import net.fabricmc.loader.api.FabricLoader;
import org.objectweb.asm.tree.ClassNode;
import org.spongepowered.asm.mixin.extensibility.IMixinConfigPlugin;
import org.spongepowered.asm.mixin.extensibility.IMixinInfo;

/**
 * ImmediatelyFast's enhanced batching, absorbed. Applies only with -Dmcopt.absorb.immediatelyfast=true (or the same key in
 * config/mcopt.properties, through the profile) and never next to the original mod, which makes the same two edits: with the
 * switch off the game is byte-for-byte vanilla. Reads the property itself so nothing of mcopt.metal.absorb.immediatelyfast
 * loads before the game does.
 */
public final class ImmediatelyFastMixinPlugin implements IMixinConfigPlugin {
	static {
		mcopt.metal.Profile.apply(); // before the flag is read, like every other mcopt mixin plugin
	}

	private static final boolean ENABLED = Boolean.getBoolean("mcopt.absorb.immediatelyfast")
		&& !FabricLoader.getInstance().isModLoaded("immediatelyfast");

	@Override
	public void onLoad(String mixinPackage) {
		if (ENABLED) {
			System.out.println("mcopt-absorb immediatelyfast: enhanced batching on (value-equal scissor snapshots, reorderable feature-renderer groups)");
		} else if (Boolean.getBoolean("mcopt.absorb.immediatelyfast")) {
			System.out.println("mcopt-absorb immediatelyfast: the ImmediatelyFast mod is loaded, its absorbed mixins stay off");
		}
	}

	@Override
	public String getRefMapperConfig() {
		return null;
	}

	@Override
	public boolean shouldApplyMixin(String targetClassName, String mixinClassName) {
		return ENABLED;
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
