package dev.garrycraft;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import net.minecraft.client.Minecraft;
import net.minecraft.server.MinecraftServer;

/**
 * Step 20: the name of the open world (and its dimension), written to garrysmod/data/garrycraft/
 * world.txt. GMod used it to save the builds of each world and restore them
 * in the next game.
 */
public final class WorldLink {
  private static Path file;
  private static long nextWrite;
  private static String written;

  private WorldLink() {}

  static void init(Path folder) {
    file = folder.resolve("world.txt");
  }

  static void tick() {
    if (file == null) return;
    long now = System.nanoTime();
    if (now < nextWrite) return;
    nextWrite = now + 1_000_000_000L;
    Minecraft mc = Minecraft.getInstance();
    MinecraftServer server = mc.getSingleplayerServer();
    String world = server == null || mc.level == null ? ""
        : BarrierLink.worldName(server) + "|" + mc.level.dimension();
    if (world.equals(written)) return;
    ShmLink.write(ShmLink.WORLD, (world + "\n").getBytes(StandardCharsets.UTF_8));
    try {
      Files.writeString(file, world + "\n", StandardCharsets.UTF_8);
      written = world;
    } catch (Exception e) {
      // retried on the next second
    }
  }
}
