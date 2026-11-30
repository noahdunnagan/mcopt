package mcopt.metal.absorb.krypton;

import java.util.List;
import java.util.Set;
import net.fabricmc.loader.api.FabricLoader;
import org.objectweb.asm.tree.ClassNode;
import org.spongepowered.asm.mixin.extensibility.IMixinConfigPlugin;
import org.spongepowered.asm.mixin.extensibility.IMixinInfo;

/**
 * -Dmcopt.absorb.krypton=true (off by default) turns on mcopt's version of Krypton's receive path: the packet splitter and the
 * decompressor stop copying every inbound frame into a fresh buffer and hand it downstream as a retained slice instead. That is
 * Krypton's only change that is pure Java (its bigger wins - native zlib and AES cipher via velocity-native - would mean a new
 * LGPL dependency and a new JNI library, so they stay out; see docs/absorb/krypton.md).
 * <p>
 * Applies only when the flag is on and the {@code krypton} mod is not loaded (with it loaded, its own mixins own the same two
 * methods and it also gives native compression; two mixins on one method can't both be right). Client only: the mixin config
 * lists these mixins under "client".
 */
public final class KryptonMixinPlugin implements IMixinConfigPlugin {
	private boolean on;

	@Override
	public void onLoad(String mixinPackage) {
		mcopt.metal.Profile.apply(); // before any flag is read
		on = Boolean.getBoolean("mcopt.absorb.krypton");
		if (!on) return;
		if (FabricLoader.getInstance().isModLoaded("krypton")) {
			on = false;
			System.out.println("mcopt-krypton: not applied: the krypton mod is loaded (it owns the same two handlers, with native compression)");
			return;
		}
		System.out.println("mcopt-krypton: inbound frames are handed over as retained slices (receiving side; -Dmcopt.absorb.krypton=false turns it off)");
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
