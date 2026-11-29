package dev.garrycraft;

import java.util.HashMap;
import java.util.Map;
import net.minecraft.core.BlockPos;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.LightBlock;

/**
 * Les lumières de GMod éclairent Minecraft : lampes et lumières du Tool Gun, lampe torche,
 * objets et PNJ en feu, lumières dynamiques des addons... GMod envoie leurs positions
 * (« LS x y z niveau ... ») ; on pose à ces endroits des blocs de lumière invisibles de
 * Minecraft (minecraft:light), seulement dans l'air, et on les retire quand la lumière bouge ou
 * s'éteint. Minecraft calcule alors lui-même l'éclairage du terrain, et sa grille de lumière
 * renvoyée à GMod éclaire aussi les objets GMod autour.
 */
public final class GlowLink {
  private static final Map<Long, Integer> placed = new HashMap<>(); // case -> niveau posé
  private static long lastUpdate;

  private GlowLink() {}

  /** Événement « LS » (thread du serveur). */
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
        // lumière illisible : ignorée
      }
    }
    // Retirer ce qui n'est plus voulu (ou dont le niveau change).
    var it = placed.entrySet().iterator();
    while (it.hasNext()) {
      var e = it.next();
      Integer want = wanted.get(e.getKey());
      if (want == null || !want.equals(e.getValue())) {
        remove(level, e.getKey());
        it.remove();
      }
    }
    // Poser les nouvelles, seulement dans l'air (jamais à la place d'un vrai bloc).
    for (var e : wanted.entrySet()) {
      if (placed.containsKey(e.getKey())) continue;
      BlockPos pos = BlockPos.of(e.getKey());
      if (!level.isLoaded(pos) || !level.getBlockState(pos).isAir()) continue;
      level.setBlock(pos, Blocks.LIGHT.defaultBlockState().setValue(LightBlock.LEVEL, e.getValue()), 2);
      placed.put(e.getKey(), e.getValue());
    }
  }

  /** GMod ne donne plus de nouvelles (fermé) : on éteint tout. Thread du serveur. */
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
