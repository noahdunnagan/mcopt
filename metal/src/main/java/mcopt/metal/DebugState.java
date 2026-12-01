package mcopt.metal;

import java.lang.reflect.Field;
import java.util.concurrent.CompletableFuture;
import net.minecraft.client.Minecraft;

/** Temporary diagnosis (-Dmcopt.debug.screen=true): what the client is showing / where it is once a second. */
final class DebugState {
	private DebugState() { }

	static void start() {
		if (!Boolean.getBoolean("mcopt.debug.screen")) return;
		Thread t = new Thread(() -> {
			Field pendingReload = null;
			try { pendingReload = Minecraft.class.getDeclaredField("pendingReload"); pendingReload.setAccessible(true); } catch (Throwable ignored) { }
			for (;;) {
				try {
					Thread.sleep(2000);
					Minecraft mc = Minecraft.getInstance();
					Object screen = mc.gui == null ? null : mc.gui.screen();
					String reload = "?";
					if (pendingReload != null) {
						Object v = pendingReload.get(mc);
						reload = v instanceof CompletableFuture<?> f ? (f.isDone() ? "done" : "pending") : String.valueOf(v);
					}
					System.out.println("[mcopt-debug] screen=" + (screen == null ? "null" : screen.getClass().getSimpleName())
						+ " level=" + (mc.level == null ? "null" : "yes")
						+ " playerTicks=" + (mc.player == null ? -1 : mc.player.tickCount)
						+ " pendingReload=" + reload + " fps=" + mc.getFps());
				} catch (Throwable t2) {
					System.out.println("[mcopt-debug] " + t2);
				}
			}
		}, "mcopt-debug");
		t.setDaemon(true);
		t.start();
	}
}
