package dev.garrycraft;

import java.io.IOException;
import java.io.RandomAccessFile;
import java.nio.charset.StandardCharsets;
import java.nio.file.Path;
import net.minecraft.client.Minecraft;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.phys.Vec3;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Étape 10 : conduite des véhicules de GMod. Tant que le joueur GMod est dans un véhicule, GMod
 * écrit la position de ses yeux dans garrysmod/data/garrycraft/vehicle.txt :
 *
 * <pre>GV3 seq auVolant viseUtilisable viseObjet [x y z]</pre>
 *
 * viseUtilisable = 1 quand le joueur GMod vise de près quelque chose qu'on peut « utiliser »
 * (véhicule, bouton, objet à porter) : la touche E sert alors à GMod au lieu d'ouvrir
 * l'inventaire. Le joueur Minecraft est alors placé à cet endroit à chaque
 * image : la caméra Minecraft (et donc toute la scène) suit le véhicule.
 */
public final class DriveLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  private static Path file;
  private static final byte[] buf = new byte[128];
  private static long lastSeq = -1, lastChange;
  private static boolean driving, body, aimUse, aimProp;
  private static double x, y, z, camX, camY, camZ;

  private DriveLink() {}

  static void init(Path folder) {
    file = folder.resolve("vehicle.txt");
  }

  static boolean driving() {
    return driving;
  }

  /**
   * Mode corps GMod (GV3 ... 2 ... pieds x y z, caméra x y z) : une arme d'addon pilote le corps du
   * joueur GMod (Metal Gear Solid V...). Le joueur Minecraft est placé sur ses pieds, et la caméra
   * de Minecraft prend celle de l'addon (à l'épaule).
   */
  public static boolean bodyCamera() {
    return driving && body;
  }

  public static double camX() { return sCam[0]; }
  public static double camY() { return sCam[1]; }
  public static double camZ() { return sCam[2]; }

  // ---- Interpolation (mode corps GMod) -------------------------------------------------------
  // GMod et Minecraft n'ont pas la même cadence d'images : prendre à chaque image de Minecraft la
  // dernière position envoyée par GMod donnait des à-coups (la même deux fois, puis un saut). On
  // garde les dernières positions avec l'heure de GMod, et on affiche la position à « maintenant
  // moins un petit retard » (environ une image de GMod), interpolée entre les deux qui l'encadrent.
  private static final int N = 32;
  private static final double[] gt = new double[N];
  private static final double[][] feetS = new double[N][3], camS = new double[N][3];
  private static int count, head;
  private static double offset = Double.NaN, interval = 1.0 / 60.0;
  private static final double[] sFeet = new double[3], sCam = new double[3];

  private static double now() {
    return System.nanoTime() * 1e-9;
  }

  private static void addSample(double gmodTime, long recvNanos) {
    int last = (head - 1 + N) % N;
    if (count > 0) {
      double dt = gmodTime - gt[last];
      if (dt <= 0) return; // déjà reçue
      if (dt > 0.5) count = 0; // longue coupure : on repart de zéro
      else interval += (Math.min(dt, 0.1) - interval) * 0.1;
    }
    // Décalage entre les deux horloges : le plus petit observé (= sans retard de transmission),
    // qui remonte doucement pour suivre une dérive éventuelle.
    double off = recvNanos * 1e-9 - gmodTime;
    if (Double.isNaN(offset) || count == 0 || off < offset) offset = off;
    else offset += 0.0005 * (off - offset);
    gt[head] = gmodTime;
    feetS[head][0] = x; feetS[head][1] = y; feetS[head][2] = z;
    camS[head][0] = camX; camS[head][1] = camY; camS[head][2] = camZ;
    head = (head + 1) % N;
    if (count < N) count++;
  }

  private static void smooth(double nowSec) {
    if (count == 0 || Double.isNaN(offset)) {
      sFeet[0] = x; sFeet[1] = y; sFeet[2] = z;
      sCam[0] = camX; sCam[1] = camY; sCam[2] = camZ;
      return;
    }
    double delay = Math.min(0.08, Math.max(0.01, interval * 1.5 + 0.004));
    double target = nowSec - offset - delay;
    int newest = (head - 1 + N) % N;
    int oldest = (head - count + N) % N;
    if (target >= gt[newest] || count == 1) {
      copy(newest, newest, 0);
      return;
    }
    if (target <= gt[oldest]) {
      copy(oldest, oldest, 0);
      return;
    }
    for (int k = 0; k < count - 1; k++) {
      int b = (newest - k + N) % N;
      int a = (b - 1 + N) % N;
      if (gt[a] <= target) {
        double span = gt[b] - gt[a];
        copy(a, b, span > 0 ? (target - gt[a]) / span : 1);
        return;
      }
    }
    copy(newest, newest, 0);
  }

  private static void copy(int a, int b, double f) {
    for (int i = 0; i < 3; i++) {
      sFeet[i] = feetS[a][i] + (feetS[b][i] - feetS[a][i]) * f;
      sCam[i] = camS[a][i] + (camS[b][i] - camS[a][i]) * f;
    }
  }

  /** On vise un objet GMod qu'un clic droit (main Minecraft) met dans l'inventaire. */
  static boolean aimProp() {
    return Overlay.isAttached() && aimProp && !driving;
  }

  /** E doit aller à GMod (au volant, ou en visant un véhicule, un bouton, un objet). */
  static boolean wantsUse() {
    return Overlay.isAttached() && (driving || aimUse);
  }

  /** Au début de chaque mise à jour de la caméra : place le joueur dans le véhicule. */
  public static void beforeCamera() {
    if (file == null) return;
    read();
    if (!driving) return;
    Player p = Minecraft.getInstance().player;
    if (p == null) return;
    double px = x, py = y, pz = z;
    if (body) {
      smooth(now());
      px = sFeet[0];
      py = sFeet[1];
      pz = sFeet[2];
    }
    double feetY = body ? py : py - p.getEyeHeight();
    p.setPos(px, feetY, pz);
    // Ancienne position = nouvelle : pas d'interpolation entre deux ticks, donc pas de saccade.
    setOld(p, px, feetY, pz);
    p.setDeltaMovement(Vec3.ZERO);
    p.resetFallDistance();
  }

  private static java.lang.reflect.Field[] oldFields;

  /** Champs xo/yo/zo et xOld/yOld/zOld de Entity, lus par réflexion (noms stables, mais prudence). */
  private static void setOld(Player p, double x, double y, double z) {
    if (oldFields == null) {
      String[] names = {"xo", "yo", "zo", "xOld", "yOld", "zOld"};
      oldFields = new java.lang.reflect.Field[names.length];
      for (int i = 0; i < names.length; i++) {
        for (Class<?> c = p.getClass(); c != null && oldFields[i] == null; c = c.getSuperclass()) {
          try {
            var f = c.getDeclaredField(names[i]);
            if (f.getType() == double.class) {
              f.setAccessible(true);
              oldFields[i] = f;
            }
          } catch (NoSuchFieldException ignored) {
            // on cherche dans la classe parente
          }
        }
      }
    }
    double[] v = {x, y, z, x, y, z};
    for (int i = 0; i < oldFields.length; i++) {
      try {
        if (oldFields[i] != null) oldFields[i].setDouble(p, v[i]);
      } catch (IllegalAccessException ignored) {
        // tant pis : légère saccade possible
      }
    }
  }

  private static void read() {
    long now = System.nanoTime();
    byte[] mem = ShmLink.readFromGmod(ShmLink.VEHICLE);
    try (RandomAccessFile f = mem != null ? null : new RandomAccessFile(file.toFile(), "r")) {
      int n = mem != null ? Math.min(mem.length, buf.length) : f.read(buf);
      if (mem != null) System.arraycopy(mem, 0, buf, 0, n);
      if (n <= 0) return;
      String[] v = new String(buf, 0, n, StandardCharsets.US_ASCII).trim().split("\\s+");
      if (v.length < 5 || !v[0].equals("GV3")) return;
      long seq = Long.parseLong(v[1]);
      if (seq != lastSeq) {
        lastSeq = seq;
        lastChange = now;
        boolean isBody = v[2].equals("2") && v.length >= 11;
        boolean in = (v[2].equals("1") && v.length >= 8) || isBody;
        aimUse = v[3].equals("1");
        aimProp = v[4].equals("1");
        if (in) {
          x = Double.parseDouble(v[5]);
          y = Double.parseDouble(v[6]);
          z = Double.parseDouble(v[7]);
        }
        if (isBody) {
          camX = Double.parseDouble(v[8]);
          camY = Double.parseDouble(v[9]);
          camZ = Double.parseDouble(v[10]);
          if (v.length >= 12) addSample(Double.parseDouble(v[11]), now);
        }
        if (isBody != body) {
          body = isBody;
          LOG.info("[GarryCraft] {}", isBody ? "Mode corps GMod : Minecraft suit le joueur GMod"
              : "Fin du mode corps GMod");
        }
        if (in != driving) {
          driving = in;
          LOG.info("[GarryCraft] {}", in ? (body ? "Corps GMod piloté par l'addon" : "Au volant d'un véhicule GMod")
              : "Sorti du véhicule GMod");
        }
      }
    } catch (IOException | NumberFormatException e) {
      // fichier absent ou en cours d'écriture : on garde l'état précédent
    }
    // GMod ne répond plus (fermé, en pause) : on rend la main au joueur.
    if (driving && now - lastChange > 1_000_000_000L) {
      driving = false;
      body = false;
      LOG.info("[GarryCraft] Plus de nouvelles du véhicule GMod : conduite arrêtée");
    }
  }
}
