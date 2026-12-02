package mcopt.metal.absorb.distanthorizons;

import java.util.List;
import java.util.Set;
import net.fabricmc.api.EnvType;
import net.fabricmc.loader.api.FabricLoader;
import org.objectweb.asm.tree.ClassNode;
import org.spongepowered.asm.mixin.extensibility.IMixinConfigPlugin;
import org.spongepowered.asm.mixin.extensibility.IMixinInfo;

/**
 * Distant Horizons' absorbed behaviour applies only with -Dmcopt.absorb.distanthorizons=true (or that key in
 * config/mcopt.properties, which Profile applies), only on the client, and only when DH itself isn't loaded: with DH in
 * the instance DH owns far terrain and its own renderer, and we don't touch the game for it.
 */
public final class DistantHorizonsMixinPlugin implements IMixinConfigPlugin {
	static {
		mcopt.metal.Profile.apply(); // before the switch is read (and so config/mcopt.properties can set it)
	}

	private static final boolean ON = Boolean.getBoolean("mcopt.absorb.distanthorizons");
	private static Boolean applies;

	@Override
	public void onLoad(String mixinPackage) {
		if (shouldApply()) {
			System.out.println("[mcopt] absorb distanthorizons: vanilla's chunk fade-in off while the far terrain draws"
				+ " (fogPx / fogHandoffPx in -Dmcopt.lod.seam's frames.csv should go to ~0)");
		}
	}

	/** The switch, the client, and DH absent. */
	private static synchronized boolean shouldApply() {
		if (applies == null) {
			FabricLoader loader = FabricLoader.getInstance();
			applies = ON && loader.getEnvironmentType() == EnvType.CLIENT && !loader.isModLoaded("distanthorizons");
		}
		return applies;
	}

	@Override
	public boolean shouldApplyMixin(String targetClassName, String mixinClassName) {
		return shouldApply();
	}

	@Override
	public String getRefMapperConfig() {
		return null;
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
