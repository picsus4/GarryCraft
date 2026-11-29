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
 * Étape 10 : les objets de GMod au repos deviennent solides dans Minecraft. GMod écrit dans
 * garrysmod/data/garrycraft/props.txt les blocs qu'ils occupent :
 *
 * <pre>
 * GP1 seq
 * x y z
 * ...
 * </pre>
 *
 * Le mod y place des blocs barrière (invisibles, solides) dans les cases vides, et les retire quand
 * l'objet bouge ou disparaît. Ces barrières sont ignorées par l'envoi du terrain à GMod (sinon
 * les objets tomberaient sur eux-mêmes). Leur liste est gardée dans
 * config/garrycraft-barrieres.txt : si Minecraft est fermé pendant la partie, elles sont retirées
 * au prochain lancement du monde.
 */
public final class BarrierLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  private static final int MAX_CELLS = 2048;

  /** Barrières posées par GarryCraft (positions BlockPos.asLong). Lu aussi par TerrainLink. */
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
        // Nouvelle partie : les barrières d'une partie précédente fermée en cours sont retirées.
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
        LOG.error("[GarryCraft] Objets solides : erreur", t);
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
      // fichier absent ou en cours d'écriture : on garde la liste précédente
    }
    // GMod fermé ou en pause depuis 2 secondes : plus aucun objet solide.
    if (now - lastChange > 2_000_000_000L) wanted = new HashSet<>();
  }

  /** Sur le thread du serveur intégré. */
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
      if (!level.getBlockState(pos).isAir()) continue; // un vrai bloc est déjà là
      if (body != null && body.intersects(new AABB(pos.getX(), pos.getY(), pos.getZ(),
          pos.getX() + 1, pos.getY() + 1, pos.getZ() + 1))) continue; // pas dans le joueur
      // Inscrite avant d'être posée : l'envoi du terrain à GMod l'ignore dès le départ.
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
      // pas grave : seul le nettoyage après un plantage en dépend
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
      if (removed > 0) LOG.info("[GarryCraft] {} barrières d'une partie précédente retirées", removed);
    } catch (IOException | NumberFormatException e) {
      // fichier illisible : rien à nettoyer
    }
  }
}
