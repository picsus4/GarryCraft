package dev.garrycraft;

import java.io.IOException;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.nio.file.AtomicMoveNotSupportedException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.Locale;
import net.minecraft.client.Minecraft;
import net.minecraft.core.BlockPos;
import net.minecraft.world.level.Level;
import net.minecraft.world.level.LightLayer;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Étape 8 : envoie à Garry's Mod la lumière de Minecraft, pour que les objets GMod soient éclairés
 * comme les blocs autour d'eux : en plein jour, la nuit, sous terre ou près d'une torche.
 *
 * <p>Fichier garrysmod/data/garrycraft/light.txt, réécrit 5 fois par seconde :
 *
 * <pre>
 * GL1 seq ox oy oz minX minY minZ sizeX sizeY sizeZ jour
 * SBSB... (2 caractères hexadécimaux par bloc : lumière du ciel puis lumière des blocs, 0 à f ;
 *          x puis z puis y le plus lent)
 * </pre>
 *
 * jour va de 0 (nuit noire) à 1000 (plein jour) : la part de la lumière du ciel qui éclaire
 * vraiment à cette heure, pluie et orage compris.
 */
public final class LightLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  private static final int RADIUS = TerrainLink.RADIUS;
  private static final int BELOW = TerrainLink.BELOW, ABOVE = TerrainLink.ABOVE;
  private static final int SX = RADIUS * 2 + 1, SY = BELOW + ABOVE + 1, SZ = RADIUS * 2 + 1;
  private static final byte[] HEX = "0123456789abcdef".getBytes(StandardCharsets.US_ASCII);

  private static Path folder;
  private static long seq, nextScan;
  private static final byte[] cells = new byte[SX * SY * SZ * 2];
  private static boolean errorLogged, dayLogged;
  private static String dayMethod;

  private LightLink() {}

  static void init(Path gmodFolder) {
    folder = gmodFolder;
  }

  /** Sur le thread de rendu, à chaque image, avec la position de la caméra. */
  static void tick(double camX, double camY, double camZ) {
    if (folder == null || !TerrainLink.hasOrigin()) return;
    Level level = Minecraft.getInstance().level;
    if (level == null) return;
    long now = System.nanoTime();
    if (now < nextScan) return;
    nextScan = now + 200_000_000L;
    try {
      int minX = (int) Math.floor(camX) - RADIUS;
      int minY = (int) Math.floor(camY) - BELOW;
      int minZ = (int) Math.floor(camZ) - RADIUS;
      var pos = new BlockPos.MutableBlockPos();
      int i = 0;
      for (int y = 0; y < SY; y++) {
        for (int z = 0; z < SZ; z++) {
          for (int x = 0; x < SX; x++) {
            pos.set(minX + x, minY + y, minZ + z);
            cells[i++] = HEX[clamp(level.getBrightness(LightLayer.SKY, pos))];
            cells[i++] = HEX[clamp(level.getBrightness(LightLayer.BLOCK, pos))];
          }
        }
      }
      int day = (int) Math.round(daylight(level) * 1000);
      String header = String.format(Locale.ROOT, "GL1 %d %d %d %d %d %d %d %d %d %d %d\n",
          ++seq, TerrainLink.ox, TerrainLink.oy, TerrainLink.oz, minX, minY, minZ, SX, SY, SZ, day);
      write(header);
    } catch (Throwable t) {
      if (!errorLogged) {
        errorLogged = true;
        LOG.error("[GarryCraft] Lecture de la lumière impossible", t);
      }
    }
  }

  private static int clamp(int v) {
    return Math.max(0, Math.min(15, v));
  }

  /**
   * Part de la lumière du ciel à cette heure. Minecraft la calcule lui-même (« skyDarken » : 0 en
   * plein jour, 11 la nuit) ; on la lit par réflexion pour rester compatible si son nom change,
   * sinon on la recalcule depuis l'heure du jour, comme le fait Minecraft.
   */
  private static double daylight(Level level) {
    Object v = call(level, "getSkyDarken");
    if (v instanceof Number n) {
      note("getSkyDarken");
      return 1.0 - Math.max(0, Math.min(11, n.intValue())) / 11.0;
    }
    v = call(level, "getDayTime");
    if (!(v instanceof Number)) {
      Object data = call(level, "getLevelData");
      if (data != null) v = call(data, "getDayTime");
    }
    if (v instanceof Number n) {
      note("getDayTime");
      double f = (n.longValue() % 24000L) / 24000.0 - 0.25;
      if (f < 0) f += 1;
      double angle = f + ((1 - (Math.cos(f * Math.PI) + 1) / 2) - f) / 3; // courbe du soleil
      double sun = Math.cos(angle * 2 * Math.PI) * 2 + 0.5;
      double d = Math.max(0, Math.min(1, sun));
      if (level.isRaining()) d *= 0.8;
      if (level.isThundering()) d *= 0.8;
      return Math.max(0, Math.min(1, d));
    }
    note(null);
    return 1.0;
  }

  private static Object call(Object target, String name) {
    try {
      for (Class<?> c = target.getClass(); c != null; c = c.getSuperclass()) {
        for (Method m : c.getDeclaredMethods()) {
          if (m.getName().equals(name) && m.getParameterCount() == 0) {
            m.setAccessible(true);
            return m.invoke(target);
          }
        }
      }
    } catch (Throwable ignored) {
      // méthode absente ou inaccessible : on essaie la suivante
    }
    return null;
  }

  private static void note(String method) {
    if (dayLogged && java.util.Objects.equals(method, dayMethod)) return;
    dayLogged = true;
    dayMethod = method;
    if (method != null) LOG.info("[GarryCraft] Heure du jour lue avec {}", method);
    else LOG.warn("[GarryCraft] Heure du jour introuvable : GMod restera en plein jour");
  }

  private static void write(String header) {
    byte[] head = header.getBytes(StandardCharsets.US_ASCII);
    byte[] all = new byte[head.length + cells.length + 1];
    System.arraycopy(head, 0, all, 0, head.length);
    System.arraycopy(cells, 0, all, head.length, cells.length);
    all[all.length - 1] = '\n';
    if (!ShmLink.needFile(ShmLink.LIGHT, ShmLink.write(ShmLink.LIGHT, all))) return;
    Path tmp = folder.resolve("light.tmp");
    Path target = folder.resolve("light.txt");
    try {
      Files.write(tmp, all);
      try {
        Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
      } catch (AtomicMoveNotSupportedException e) {
        Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING);
      }
    } catch (IOException e) {
      // GMod lit peut-être le fichier : on réessaie au prochain passage
    }
  }
}
