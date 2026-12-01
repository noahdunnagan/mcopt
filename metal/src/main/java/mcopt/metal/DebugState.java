package mcopt.metal;

import net.minecraft.client.Minecraft;

/** Temporary diagnosis (-Dmcopt.debug.screen=true): what the client is showing / where it is once a second. */
final class DebugState {
	private DebugState() { }

	static void start() {
		if (!Boolean.getBoolean("mcopt.debug.screen")) return;
		Thread t = new Thread(() -> {
			for (;;) {
				try {
					Thread.sleep(2000);
					Minecraft mc = Minecraft.getInstance();
					Object screen = mc.gui == null ? null : mc.gui.screen();
					System.out.println("[mcopt-debug] screen=" + (screen == null ? "null" : screen.getClass().getSimpleName())
						+ " level=" + (mc.level == null ? "null" : "yes")
						+ " playerTicks=" + (mc.player == null ? -1 : mc.player.tickCount)
						+ " gameTime=" + (mc.level == null ? -1 : mc.level.getGameTime())
						+ " fps=" + mc.getFps());
				} catch (Throwable t2) {
					System.out.println("[mcopt-debug] " + t2);
				}
			}
		}, "mcopt-debug");
		t.setDaemon(true);
		t.start();
	}
}
