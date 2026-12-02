package mcopt.metal.absorb.entityculling;

import java.util.List;
import java.util.Set;
import net.fabricmc.api.EnvType;
import net.fabricmc.loader.api.FabricLoader;
import org.objectweb.asm.tree.ClassNode;
import org.spongepowered.asm.mixin.extensibility.IMixinConfigPlugin;
import org.spongepowered.asm.mixin.extensibility.IMixinInfo;

/**
 * Entity culling's mixins apply only with -Dmcopt.absorb.entityculling=true|ab, only on the client, and only when the mod this
 * absorbs (id {@code entityculling}) is not installed: with any of that missing, the game is byte-for-byte what it is without them.
 * Reads the properties itself so nothing of mcopt.metal.absorb.entityculling loads before the game does.
 */
public final class EntityCullingMixinPlugin implements IMixinConfigPlugin {
	static {
		mcopt.metal.Profile.apply(); // before any flag is read
	}

	private static final String PROP = "mcopt.absorb.entityculling";
	private static final boolean WANTED = Boolean.getBoolean(PROP) || "ab".equals(System.getProperty(PROP, "").trim());
	private static final boolean ENABLED = WANTED && installedAbsent() && client();

	private static boolean installedAbsent() {
		try {
			return !FabricLoader.getInstance().isModLoaded("entityculling");
		} catch (Throwable t) {
			return false;
		}
	}

	private static boolean client() {
		try {
			return FabricLoader.getInstance().getEnvironmentType() == EnvType.CLIENT;
		} catch (Throwable t) {
			return false;
		}
	}

	@Override
	public void onLoad(String mixinPackage) {
		if (!WANTED) return;
		if (!ENABLED) System.out.println("mcopt-absorb: entityculling not applied (" + (client() ? "the entityculling mod is loaded" : "not a client") + ")");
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
