package dev.garrycraft;

import java.util.HashMap;
import java.util.Map;
import net.minecraft.core.BlockPos;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.LightBlock;

/**
 * GMod lights light up Minecraft: Tool Gun lamps and lights, flashlight,
 * burning objects and NPCs, addon dynamic lights... GMod sends their positions
 * ("LS x y z level ..."); we place invisible Minecraft light blocks at those spots
 * (minecraft:light), only in the air, and remove them when the light moves or
 * goes out. Minecraft then computes the terrain lighting itself, and its light grid
 * sent back to GMod also lights the GMod objects around.
 */
public final class GlowLink {
  private static final Map<Long, Integer> placed = new HashMap<>(); // cell -> placed level
  private static long lastUpdate;

  private GlowLink() {}

  /** "LS" event (server thread). */
  static void apply(ServerLevel level, String[] f) {
    lastUpdate = System.currentTimeMillis();
    Map<Long, Integer> wanted = new HashMap<>();
    for (int i = 2; i + 3 < f.length; i += 4) {
      try {
        int x = (int) Math.floor(Double.parseDouble(f[i]));
        int y = (int) Math.floor(Double.parseDouble(f[i + 1]));
        int z = (int) Math.floor(Double.parseDouble(f[i + 2]));
        int lvl = Math.max(1, Math.min(15, Integer.parseInt(f[i + 3])));
        long key = BlockPos.asLong(x, y, z);
        wanted.merge(key, lvl, Math::max);
      } catch (NumberFormatException ignored) {
        // unreadable light: ignored
      }
    }
    // Remove what is no longer wanted (or whose level changes).
    var it = placed.entrySet().iterator();
    while (it.hasNext()) {
      var e = it.next();
      Integer want = wanted.get(e.getKey());
      if (want == null || !want.equals(e.getValue())) {
        remove(level, e.getKey());
        it.remove();
      }
    }
    // Place the new ones, only in the air (never in place of a real block).
    for (var e : wanted.entrySet()) {
      if (placed.containsKey(e.getKey())) continue;
      BlockPos pos = BlockPos.of(e.getKey());
      if (!level.isLoaded(pos) || !level.getBlockState(pos).isAir()) continue;
      level.setBlock(pos, Blocks.LIGHT.defaultBlockState().setValue(LightBlock.LEVEL, e.getValue()), 2);
      placed.put(e.getKey(), e.getValue());
    }
  }

  /** GMod stops sending news (closed): everything is turned off. Server thread. */
  static void checkTimeout(ServerLevel level) {
    if (placed.isEmpty() || System.currentTimeMillis() - lastUpdate < 3000) return;
    clear(level);
  }

  static void clear(ServerLevel level) {
    for (long key : placed.keySet()) remove(level, key);
    placed.clear();
  }

  private static void remove(ServerLevel level, long key) {
    BlockPos pos = BlockPos.of(key);
    if (level.isLoaded(pos) && level.getBlockState(pos).is(Blocks.LIGHT)) {
      level.setBlock(pos, Blocks.AIR.defaultBlockState(), 2);
    }
  }
}
