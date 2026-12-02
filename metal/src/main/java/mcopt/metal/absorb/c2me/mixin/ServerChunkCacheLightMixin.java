package mcopt.metal.absorb.c2me.mixin;

import java.util.Set;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.function.BooleanSupplier;
import mcopt.metal.absorb.c2me.AbsorbC2me;
import net.minecraft.core.SectionPos;
import net.minecraft.server.level.ChunkHolder;
import net.minecraft.server.level.ServerChunkCache;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.world.level.LightLayer;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.Unique;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

/**
 * -Dmcopt.absorb.c2me=true: a light update is queued and applied at the head of the level's next tick instead of being one
 * main-thread task per update (C2ME's opts-scheduling; see {@link AbsorbC2me}). The queue is per level: the light engine's
 * threads only add to it (ConcurrentLinkedQueue), the level tick drains it.
 *
 * <p>The batching switch is turned on by the first tick. Before any tick has run - and if the `tick` hook did not apply,
 * since the config uses defaultRequire 0 - updates take vanilla's path unchanged, so a missing hook degrades to vanilla and
 * can never drop an update.
 */
@Mixin(ServerChunkCache.class)
abstract class ServerChunkCacheLightMixin {
	@Shadow @Final private ServerLevel level;
	@Shadow @Final private Set<ChunkHolder> chunkHoldersToBroadcast;
	/** Pending updates: the light engine's threads add, the level tick drains. */
	@Unique private final ConcurrentLinkedQueue<SectionPos> mcopt$blockLight = new ConcurrentLinkedQueue<>();
	@Unique private final ConcurrentLinkedQueue<SectionPos> mcopt$skyLight = new ConcurrentLinkedQueue<>();
	/** Set by the first tick, read by the light threads; false keeps vanilla's per-update task. */
	@Unique private volatile boolean mcopt$batching;

	@Shadow
	private ChunkHolder getVisibleChunkIfPresent(long key) {
		throw new AssertionError(); // the body is dropped: the call goes to ServerChunkCache's own method
	}

	@Inject(method = "onLightUpdate", at = @At("HEAD"), cancellable = true)
	private void mcopt$queueLightUpdate(LightLayer layer, SectionPos pos, CallbackInfo ci) {
		if (!mcopt$batching) return;
		if (layer == LightLayer.SKY) mcopt$skyLight.add(pos);
		else mcopt$blockLight.add(pos);
		ci.cancel();
	}

	@Inject(method = "tick", at = @At("HEAD"))
	private void mcopt$applyLightUpdates(BooleanSupplier haveTime, boolean tickChunks, CallbackInfo ci) {
		mcopt$batching = true;
		int n = 0;
		SectionPos pos;
		while ((pos = mcopt$blockLight.poll()) != null) {
			mcopt$lightChanged(LightLayer.BLOCK, pos);
			n++;
		}
		while ((pos = mcopt$skyLight.poll()) != null) {
			mcopt$lightChanged(LightLayer.SKY, pos);
			n++;
		}
		AbsorbC2me.tick(n, level.getServer());
	}

	/** Vanilla's task body (ServerChunkCache.lambda$onLightUpdate$0), on the main thread. */
	@Unique
	private void mcopt$lightChanged(LightLayer layer, SectionPos pos) {
		ChunkHolder chunk = getVisibleChunkIfPresent(pos.chunk().pack());
		if (chunk != null && chunk.sectionLightChanged(layer, pos.y())) chunkHoldersToBroadcast.add(chunk);
	}
}
