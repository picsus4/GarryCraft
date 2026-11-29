package dev.garrycraft;

import java.io.IOException;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import net.fabricmc.loader.api.FabricLoader;
import net.minecraft.client.Minecraft;
import net.minecraft.core.BlockPos;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.phys.AABB;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Step 10: GMod objects at rest become solid in Minecraft. GMod writes into
 * garrysmod/data/garrycraft/props.txt the blocks they occupy:
 *
 * <pre>
 * GP1 seq
 * x y z
 * ...
 * </pre>
 *
 * The mod places barrier blocks (invisible, solid) in the empty cells, and removes them when
 * the object moves or disappears. These barriers are ignored when the terrain is sent to GMod (otherwise
 * the objects would fall onto themselves). Their list is kept in
 * config/garrycraft-barrieres.txt: if Minecraft is closed during the game, they are removed
 * the next time the world is launched.
 */
public final class BarrierLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  private static final int MAX_CELLS = 2048;

  /** Barriers placed by GarryCraft (BlockPos.asLong positions). Also read by TerrainLink. */
  private static final Set<Long> placed = ConcurrentHashMap.newKeySet();

  private static Path file, record;
  private static long nextRead, lastSeq = -1, lastChange;
  private static Set<Long> wanted = new HashSet<>();
  private static Object lastServer;
  private static boolean errorLogged, cleanedOld;

  private BarrierLink() {}

  static void init(Path folder) {
    file = folder.resolve("props.txt");
    record = FabricLoader.getInstance().getConfigDir().resolve("garrycraft-barrieres.txt");
  }

  static boolean isOurs(long pos) {
    return placed.contains(pos);
  }

  static void tick() {
    if (file == null) return;
    long now = System.nanoTime();
    if (now < nextRead) return;
    nextRead = now + 100_000_000L;
    Minecraft mc = Minecraft.getInstance();
    MinecraftServer server = mc.getSingleplayerServer();
    if (server == null || mc.level == null || mc.player == null) return;
    try {
      if (server != lastServer) {
        // New game: the barriers of a previous game closed mid-way are removed.
        lastServer = server;
        placed.clear();
        cleanedOld = false;
      }
      readWanted(now);
      Set<Long> target = new HashSet<>(wanted);
      var dimension = mc.level.dimension();
      var playerId = mc.player.getUUID();
      boolean cleanOld = !cleanedOld;
      cleanedOld = true;
      server.execute(() -> sync(server, server.getLevel(dimension), playerId, target, cleanOld));
    } catch (Throwable t) {
      if (!errorLogged) {
        errorLogged = true;
        LOG.error("[GarryCraft] Solid objects: error", t);
      }
    }
  }

  private static void readWanted(long now) {
    try {
      List<String> lines = ShmLink.readLines(ShmLink.PROPS, file);
      if (!lines.isEmpty() && lines.get(0).startsWith("GP1 ")) {
        long seq = Long.parseLong(lines.get(0).substring(4).trim());
        if (seq != lastSeq) {
          lastSeq = seq;
          lastChange = now;
          Set<Long> cells = new HashSet<>();
          for (int i = 1; i < lines.size() && cells.size() < MAX_CELLS; i++) {
            String[] v = lines.get(i).trim().split(" ");
            if (v.length != 3) continue;
            cells.add(BlockPos.asLong(Integer.parseInt(v[0]), Integer.parseInt(v[1]),
                Integer.parseInt(v[2])));
          }
          wanted = cells;
        }
      }
    } catch (IOException | NumberFormatException e) {
      // file missing or being written: keep the previous list
    }
    // GMod closed or paused for 2 seconds: no more solid objects.
    if (now - lastChange > 2_000_000_000L) wanted = new HashSet<>();
  }

  /** On the integrated server thread. */
  private static void sync(MinecraftServer server, ServerLevel level, java.util.UUID playerId,
      Set<Long> target, boolean cleanOld) {
    if (level == null) return;
    String world = worldName(server) + " " + level.dimension();
    if (cleanOld) removeRecorded(level, world);
    Player player = level.getPlayerByUUID(playerId);
    AABB body = player != null ? player.getBoundingBox().inflate(0.3) : null;
    boolean changed = false;
    BlockState barrier = Blocks.BARRIER.defaultBlockState();
    BlockState air = Blocks.AIR.defaultBlockState();

    for (Long cell : new ArrayList<>(placed)) {
      if (target.contains(cell)) continue;
      BlockPos pos = BlockPos.of(cell);
      if (level.getBlockState(pos).is(Blocks.BARRIER)) level.setBlock(pos, air, 3);
      placed.remove(cell);
      changed = true;
    }
    for (Long cell : target) {
      if (placed.contains(cell)) continue;
      BlockPos pos = BlockPos.of(cell);
      if (!level.getBlockState(pos).isAir()) continue; // a real block is already there
      if (body != null && body.intersects(new AABB(pos.getX(), pos.getY(), pos.getZ(),
          pos.getX() + 1, pos.getY() + 1, pos.getZ() + 1))) continue; // not inside the player
      // Recorded before being placed: the terrain sent to GMod ignores it from the start.
      placed.add(cell);
      level.setBlock(pos, barrier, 3);
      changed = true;
    }
    if (changed) saveRecord(world);
  }

  static String worldName(MinecraftServer server) {
    try {
      Object data = call(server, "getWorldData");
      return String.valueOf(call(data, "getLevelName")).replace(' ', '_');
    } catch (Throwable t) {
      return "monde";
    }
  }

  private static Object call(Object target, String name) throws Exception {
    for (Class<?> c = target.getClass(); c != null; c = c.getSuperclass()) {
      for (Method m : c.getDeclaredMethods()) {
        if (m.getName().equals(name) && m.getParameterCount() == 0) {
          m.setAccessible(true);
          return m.invoke(target);
        }
      }
    }
    for (Method m : target.getClass().getMethods()) {
      if (m.getName().equals(name) && m.getParameterCount() == 0) return m.invoke(target);
    }
    throw new NoSuchMethodException(name);
  }

  private static void saveRecord(String world) {
    StringBuilder sb = new StringBuilder(world.replace(' ', '|')).append('\n');
    for (Long cell : placed) sb.append(cell).append('\n');
    try {
      Files.writeString(record, sb.toString(), StandardCharsets.UTF_8);
    } catch (IOException ignored) {
      // not a problem: only the cleanup after a crash depends on it
    }
  }

  private static void removeRecorded(ServerLevel level, String world) {
    try {
      if (!Files.exists(record)) return;
      List<String> lines = Files.readAllLines(record, StandardCharsets.UTF_8);
      if (lines.isEmpty() || !lines.get(0).equals(world.replace(' ', '|'))) return;
      int removed = 0;
      for (int i = 1; i < lines.size(); i++) {
        BlockPos pos = BlockPos.of(Long.parseLong(lines.get(i).trim()));
        if (level.getBlockState(pos).is(Blocks.BARRIER)) {
          level.setBlock(pos, Blocks.AIR.defaultBlockState(), 3);
          removed++;
        }
      }
      Files.writeString(record, world.replace(' ', '|') + "\n", StandardCharsets.UTF_8);
      if (removed > 0) LOG.info("[GarryCraft] {} barriers from a previous game removed", removed);
    } catch (IOException | NumberFormatException e) {
      // unreadable file: nothing to clean up
    }
  }
}
