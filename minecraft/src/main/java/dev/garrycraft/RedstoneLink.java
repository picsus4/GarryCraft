package dev.garrycraft;

import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import net.minecraft.client.Minecraft;
import net.minecraft.core.BlockPos;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.state.BlockState;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Étape 20 : la redstone reliée à GMod.
 *
 * <p>GMod écrit garrysmod/data/garrycraft/redstone.txt (5 fois par seconde) :
 *
 * <pre>
 * GR1 seq
 * R id x y z        un récepteur GMod (lampe, lumière, propulseur, émetteur, dynamite...)
 * S x y z 0|1       un bouton GMod, enfoncé ou non
 * </pre>
 *
 * Un récepteur collé à une source de redstone (levier, bouton, torche, poudre, bloc de redstone)
 * s'allume : « R id 1/0 » dans mc_events.txt, à chaque changement. Un bouton GMod enfoncé place un
 * bloc de redstone dans sa case (retiré quand il est relâché ou déplacé).
 */
public final class RedstoneLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");

  private static Path file;
  private static long nextRead, lastSeq = -1, lastChange;
  private static final Map<Integer, Boolean> receiverState = new HashMap<>(); // serveur
  private static final Set<Long> powerBlocks = new HashSet<>(); // blocs de redstone posés (serveur)
  private static boolean errorLogged, announced;

  private record Receiver(int id, BlockPos pos) {}

  private RedstoneLink() {}

  static void init(Path folder) {
    file = folder.resolve("redstone.txt");
  }

  static void tick() {
    if (file == null) return;
    long now = System.nanoTime();
    if (now < nextRead) return;
    nextRead = now + 200_000_000L;
    Minecraft mc = Minecraft.getInstance();
    MinecraftServer server = mc.getSingleplayerServer();
    if (server == null || mc.level == null) return;
    List<Receiver> receivers = new ArrayList<>();
    Set<Long> pressed = new HashSet<>();
    try {
      List<String> lines = ShmLink.readLines(ShmLink.REDSTONE, file);
      if (lines.isEmpty() || !lines.get(0).startsWith("GR1 ")) return;
      long seq = Long.parseLong(lines.get(0).substring(4).trim());
      if (seq != lastSeq) {
        lastSeq = seq;
        lastChange = now;
      }
      boolean stale = now - lastChange > 2_000_000_000L; // GMod fermé : on relâche tout
      for (int i = 1; i < lines.size() && !stale; i++) {
        String[] v = lines.get(i).trim().split(" ");
        if (v.length >= 5 && v[0].equals("R")) {
          receivers.add(new Receiver(Integer.parseInt(v[1]),
              new BlockPos(Integer.parseInt(v[2]), Integer.parseInt(v[3]), Integer.parseInt(v[4]))));
        } else if (v.length >= 5 && v[0].equals("S") && v[4].equals("1")) {
          pressed.add(BlockPos.asLong(Integer.parseInt(v[1]), Integer.parseInt(v[2]), Integer.parseInt(v[3])));
        }
      }
    } catch (Exception e) {
      return; // fichier absent ou en cours d'écriture
    }
    var dimension = mc.level.dimension();
    server.execute(() -> {
      try {
        sync(server.getLevel(dimension), receivers, pressed);
      } catch (Throwable t) {
        if (!errorLogged) {
          errorLogged = true;
          LOG.error("[GarryCraft] Redstone : erreur", t);
        }
      }
    });
  }

  /** Sur le thread du serveur intégré. */
  private static void sync(ServerLevel level, List<Receiver> receivers, Set<Long> pressed) {
    if (level == null) return;
    // Boutons GMod -> blocs de redstone.
    BlockState power = Blocks.REDSTONE_BLOCK.defaultBlockState();
    for (Long cell : new ArrayList<>(powerBlocks)) {
      if (pressed.contains(cell)) continue;
      BlockPos pos = BlockPos.of(cell);
      if (level.getBlockState(pos).is(Blocks.REDSTONE_BLOCK)) {
        // La case redevient une barrière si l'objet GMod y est toujours, sinon de l'air.
        level.setBlock(pos, BarrierLink.isOurs(cell) ? Blocks.BARRIER.defaultBlockState()
            : Blocks.AIR.defaultBlockState(), 3);
      }
      powerBlocks.remove(cell);
    }
    for (Long cell : pressed) {
      if (powerBlocks.contains(cell)) continue;
      BlockPos pos = BlockPos.of(cell);
      BlockState there = level.getBlockState(pos);
      if (there.isAir() || BarrierLink.isOurs(cell)) {
        level.setBlock(pos, power, 3);
        powerBlocks.add(cell);
      }
    }
    // Redstone -> récepteurs GMod.
    Set<Integer> seen = new HashSet<>();
    for (Receiver r : receivers) {
      seen.add(r.id());
      boolean on = level.hasNeighborSignal(r.pos()) || level.hasNeighborSignal(r.pos().below());
      Boolean before = receiverState.put(r.id(), on);
      if (before == null ? on : before != on) {
        EventLink.sendToGmod("R " + r.id() + " " + (on ? 1 : 0));
        if (!announced) {
          announced = true;
          LOG.info("[GarryCraft] Redstone : un objet GMod reçoit du courant de Minecraft");
        }
      }
    }
    receiverState.keySet().retainAll(seen);
  }
}
