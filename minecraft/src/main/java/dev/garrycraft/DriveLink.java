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
 * Step 10: driving GMod vehicles. While the GMod player is in a vehicle, GMod
 * writes the position of its eyes into garrysmod/data/garrycraft/vehicle.txt:
 *
 * <pre>GV3 seq driving aimUsable aimProp [x y z]</pre>
 *
 * aimUsable = 1 when the GMod player is aiming up close at something that can be "used"
 * (vehicle, button, object to carry): the E key then goes to GMod instead of opening
 * the inventory. The Minecraft player is then placed at that spot every
 * frame: the Minecraft camera (and therefore the whole scene) follows the vehicle.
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
   * GMod body mode (GV3 ... 2 ... feet x y z, camera x y z): an addon weapon drives the body of the
   * GMod player (Metal Gear Solid V...). The Minecraft player is placed on its feet, and the Minecraft
   * camera takes the addon's (over the shoulder).
   */
  public static boolean bodyCamera() {
    return driving && body;
  }

  public static double camX() { return sCam[0]; }
  public static double camY() { return sCam[1]; }
  public static double camZ() { return sCam[2]; }

  // ---- Interpolation (GMod body mode) --------------------------------------------------------
  // GMod and Minecraft do not run at the same frame rate: taking, on every Minecraft frame, the
  // last position sent by GMod caused stutters (the same one twice, then a jump). We
  // keep the last positions with GMod's time, and show the position at "now
  // minus a small delay" (about one GMod frame), interpolated between the two around it.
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
      if (dt <= 0) return; // already received
      if (dt > 0.5) count = 0; // long gap: start over
      else interval += (Math.min(dt, 0.1) - interval) * 0.1;
    }
    // Offset between the two clocks: the smallest one observed (= without transmission delay),
    // slowly rising to follow any drift.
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

  /** Aiming at a GMod object that a right click (Minecraft hand) puts into the inventory. */
  static boolean aimProp() {
    return Overlay.isAttached() && aimProp && !driving;
  }

  /** E must go to GMod (driving, or aiming at a vehicle, a button, an object). */
  static boolean wantsUse() {
    return Overlay.isAttached() && (driving || aimUse);
  }

  /** At the start of every camera update: places the player in the vehicle. */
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
    // Old position = new one: no interpolation between two ticks, so no stutter.
    setOld(p, px, feetY, pz);
    p.setDeltaMovement(Vec3.ZERO);
    p.resetFallDistance();
  }

  private static java.lang.reflect.Field[] oldFields;

  /** Entity xo/yo/zo and xOld/yOld/zOld fields, read through reflection (stable names, but be careful). */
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
            // look in the parent class
          }
        }
      }
    }
    double[] v = {x, y, z, x, y, z};
    for (int i = 0; i < oldFields.length; i++) {
      try {
        if (oldFields[i] != null) oldFields[i].setDouble(p, v[i]);
      } catch (IllegalAccessException ignored) {
        // never mind: slight stutter possible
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
          LOG.info("[GarryCraft] {}", isBody ? "GMod body mode: Minecraft follows the GMod player"
              : "GMod body mode off");
        }
        if (in != driving) {
          driving = in;
          LOG.info("[GarryCraft] {}", in ? (body ? "GMod body driven by the addon" : "Driving a GMod vehicle")
              : "Got out of the GMod vehicle");
        }
      }
    } catch (IOException | NumberFormatException e) {
      // file missing or being written: keep the previous state
    }
    // GMod no longer answers (closed, paused): control goes back to the player.
    if (driving && now - lastChange > 1_000_000_000L) {
      driving = false;
      body = false;
      LOG.info("[GarryCraft] No more news from the GMod vehicle: driving stopped");
    }
  }
}
