package mcopt.metal.absorb.c2me;

import net.minecraft.server.MinecraftServer;

/**
 * The part of C2ME (mod id `c2me`) that mcopt absorbs: light-update task coalescing from C2ME's scheduling module
 * (com.ishland.c2me.opts.scheduling.mixin.task_scheduling.MixinServerChunkManager). Everything is behind
 * -Dmcopt.absorb.c2me=true (default off), client only, and the mixin config steps aside when C2ME is loaded.
 *
 * <p>C2ME's version marks the dirty light sections of each chunk holder in an {@code AtomicIntegerArray} pair and queues
 * one main-thread task per chunk holder. Vanilla instead queues one task per light update on
 * {@code ServerChunkCache.mainThreadProcessor}, and each of those tasks makes
 * {@code ServerChunkCache.MainThreadExecutor.pollTask} run {@code runDistanceManagerUpdates} (ticket propagation, chunk
 * holder promotion, generation task dispatch) before it runs. Here every update waits in a plain concurrent queue (per
 * layer, per level) and the whole batch is applied once at the head of the next {@code ServerChunkCache.tick}, on the
 * main thread, so no task is submitted at all. The only state touched is {@code ChunkHolder}'s own dirty-section bit sets
 * and {@code chunkHoldersToBroadcast}, on the main thread, exactly as vanilla touches it inside its task.
 *
 * <p>Broadcast timing is unchanged: vanilla's tasks run after the tick they were queued in and are flushed by
 * {@code broadcastChangedChunks} of the next tick; the batch applied at the head of that same tick is flushed by the same
 * call. Repeated updates of one section are harmless in both: {@code ChunkHolder.sectionLightChanged} only sets a bit.
 *
 * <p>A/B: every applied update is one main-thread task vanilla would have submitted. With
 * -Dmcopt.absorb.c2me.stats=true a line is printed once a minute with the count and the integrated server's own tick
 * times (MinecraftServer.getTickTimesNanos) as p50/p99.
 */
public final class AbsorbC2me {
	/** -Dmcopt.absorb.c2me=true: the absorbed mixins apply (client only, and only when C2ME is not loaded). */
	public static final boolean ON = Boolean.getBoolean("mcopt.absorb.c2me");
	/** -Dmcopt.absorb.c2me.stats=true: one line per minute with the server's own tick times. */
	public static final boolean STATS = ON && Boolean.getBoolean("mcopt.absorb.c2me.stats");

	private static final long REPORT_TICKS = 1200L; // a minute of ticks
	private static long applied;
	private static long ticks;

	private AbsorbC2me() {
	}

	/**
	 * One level tick, on the main thread: {@code n} light updates were applied, each one a main-thread task vanilla would
	 * have queued. Counting only happens with -Dmcopt.absorb.c2me.stats.
	 */
	public static void tick(int n, MinecraftServer server) {
		if (!STATS) return;
		applied += n;
		if (++ticks % REPORT_TICKS != 0L) return;
		long[] times = server.getTickTimesNanos().clone();
		java.util.Arrays.sort(times);
		System.out.printf("mcopt-absorb-c2me: %d light updates applied (%d main-thread tasks not submitted), %.1f per tick; server tick p50 %.1f ms, p99 %.1f ms%n",
			applied, applied, applied / (double) ticks, ms(times, 0.50), ms(times, 0.99));
	}

	private static double ms(long[] sorted, double quantile) {
		if (sorted.length == 0) return Double.NaN;
		return sorted[Math.max(0, Math.min(sorted.length - 1, (int) Math.round(quantile * sorted.length) - 1))] / 1e6;
	}
}
