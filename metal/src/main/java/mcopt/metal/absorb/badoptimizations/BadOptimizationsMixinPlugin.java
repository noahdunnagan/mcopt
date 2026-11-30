package mcopt.metal.absorb.badoptimizations;

import java.util.List;
import java.util.Set;
import mcopt.metal.Profile;
import net.fabricmc.api.EnvType;
import net.fabricmc.loader.api.FabricLoader;
import org.objectweb.asm.tree.ClassNode;
import org.spongepowered.asm.mixin.extensibility.IMixinConfigPlugin;
import org.spongepowered.asm.mixin.extensibility.IMixinInfo;

/**
 * -Dmcopt.absorb.badoptimizations=true (off by default) applies mcopt's versions of BadOptimizations' exact per-frame
 * elisions: the debug renderer pass with no renderer enabled, the toast extract with no toast to draw, and the FOV
 * modifier when FOV effects are off (fovEffectScale = 0). Each one replaces work whose vanilla result is already a
 * no-op, so the mixin changes no pixel. Client only, and only when the original {@code badoptimizations} mod is
 * absent (with it loaded its own mixins own the same methods); see docs/absorb/badoptimizations.md.
 */
public final class BadOptimizationsMixinPlugin implements IMixinConfigPlugin {
	private static final boolean ELIGIBLE = eligible();
	private static final boolean CAMERA_LOCK_ON = modLoaded("camera_lock_on");

	private static boolean modLoaded(String id) {
		try {
			return FabricLoader.getInstance().isModLoaded(id);
		} catch (Throwable t) {
			return false;
		}
	}

	private static boolean eligible() {
		Profile.apply(); // before the flag is read: a profile or config/mcopt.properties may set it
		if (!Boolean.parseBoolean(System.getProperty("mcopt.absorb.badoptimizations", "false"))) return false;
		try {
			FabricLoader loader = FabricLoader.getInstance();
			if (loader.getEnvironmentType() != EnvType.CLIENT) return false;
			if (loader.isModLoaded("badoptimizations")) {
				System.out.println("[mcopt] absorb: badoptimizations is installed, mcopt's badoptimizations stays off");
				return false;
			}
			System.out.println("[mcopt] absorb: badoptimizations fast paths on (empty debug renderer/toasts, FOV effects off)");
			return true;
		} catch (Throwable t) {
			return false;
		}
	}

	@Override public void onLoad(String mixinPackage) { }

	@Override public String getRefMapperConfig() { return null; }

	@Override public boolean shouldApplyMixin(String targetClassName, String mixinClassName) {
		if (!ELIGIBLE) return false;
		// BadOptimizations declares camera_lock_on incompatible with its FOV shortcut; the same conflict applies here
		return !(CAMERA_LOCK_ON && mixinClassName.endsWith(".AbstractClientPlayerMixin"));
	}

	@Override public void acceptTargets(Set<String> myTargets, Set<String> otherTargets) { }

	@Override public List<String> getMixins() { return null; }

	@Override public void preApply(String targetClassName, ClassNode targetClass, String mixinClassName, IMixinInfo mixinInfo) { }

	@Override public void postApply(String targetClassName, ClassNode targetClass, String mixinClassName, IMixinInfo mixinInfo) { }
}
