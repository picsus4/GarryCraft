package dev.garrycraft;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.AtomicMoveNotSupportedException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.HashMap;
import java.util.Locale;
import java.util.Map;
import net.minecraft.client.Minecraft;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.LivingEntity;
import net.minecraft.world.level.Level;
import net.minecraft.world.phys.AABB;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Step 10: Minecraft mobs also exist in GMod (invisible boxes): thrown objects
 * hit them, vehicles run them over, GMod NPCs fight them.
 *
 * <p>File garrysmod/data/garrycraft/mobs.txt, rewritten 20 times per second:
 *
 * <pre>
 * GM1 seq
 * id type x y z width height hostile kind     (kind: m = mob, o = grabbable object)
 * P id type x y z vx vy vz
 * ...
 * </pre>
 *
 * (x, y, z) = position of the feet in blocks; hostile = 1 for monsters. The "P" lines are
 * the projectiles (arrows, tridents, fireballs, snowballs...): GMod looks at what they
 * go through between two updates and hurts or pushes its objects and NPCs.
 */
public final class MobLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  private static final double RANGE = 32;
  private static final int MAX_MOBS = 64;

  private static Path folder;
  private static long seq, nextScan;
  private static boolean errorLogged;
  private static final Map<Class<?>, Boolean> hostileCache = new HashMap<>();

  private MobLink() {}

  static void init(Path gmodFolder) {
    folder = gmodFolder;
  }

  static void tick() {
    if (folder == null) return;
    long now = System.nanoTime();
    if (now < nextScan) return;
    // Memory channel: every frame (at most 240 times per second), positions interpolated as
    // on screen; otherwise 20 times per second.
    nextScan = now + (ShmLink.gmodAlive() ? 4_000_000L : 50_000_000L);
    Minecraft mc = Minecraft.getInstance();
    Level level = mc.level;
    if (level == null || mc.player == null || !TerrainLink.hasOrigin()) return;
    try {
      StringBuilder sb = new StringBuilder(4096);
      sb.append("GM1 ").append(++seq).append('\n');
      int count = 0;
      AABB area = mc.player.getBoundingBox().inflate(RANGE);
      float pt = mc.getDeltaTracker().getGameTimeDeltaPartialTick(true);
      for (Entity e : level.getEntities((Entity) null, area, e -> true)) {
        if (e == mc.player || !e.isAlive()) continue;
        var pos = e.getPosition(pt); // position shown on this frame
        // Invisible doubles of the GMod NPCs (see ProxyLink): already present in GMod.
        if (e.isInvisible() && e.getClass().getSimpleName().equals("IronGolem")) continue;
        if (!(e instanceof LivingEntity)) {
          var v = e.getDeltaMovement();
          boolean isProjectile = projectile(e);
          if (isProjectile) {
            sb.append(String.format(Locale.ROOT, "P %d %s %.3f %.3f %.3f %.3f %.3f %.3f\n",
                e.getId(), e.getClass().getSimpleName(), pos.x, pos.y, pos.z, v.x, v.y, v.z));
          }
          // Objects the Physgun and the Gravity Gun can grab: items on the ground, minecarts,
          // boats, lit TNT, falling blocks... and stuck arrows (motionless).
          boolean grabbable = grabbableObject(e) || (isProjectile && v.lengthSqr() < 1e-4);
          if (grabbable) {
            sb.append(String.format(Locale.ROOT, "%d %s %.3f %.3f %.3f %.3f %.3f 0 o\n",
                e.getId(), e.getClass().getSimpleName(), pos.x, pos.y, pos.z,
                Math.max(e.getBbWidth(), 0.4), Math.max(e.getBbHeight(), 0.4)));
            if (++count >= MAX_MOBS) break;
          }
          continue;
        }
        sb.append(String.format(Locale.ROOT, "%d %s %.3f %.3f %.3f %.3f %.3f %d m\n",
            e.getId(), e.getClass().getSimpleName(), pos.x, pos.y, pos.z,
            e.getBbWidth(), e.getBbHeight(), hostile(e) ? 1 : 0));
        if (++count >= MAX_MOBS) break;
      }
      write(sb.toString());
    } catch (Throwable t) {
      if (!errorLogged) {
        errorLogged = true;
        LOG.error("[GarryCraft] Could not send the mobs to GMod", t);
      }
    }
  }

  private static final Map<Class<?>, Boolean> objectCache = new HashMap<>();
  private static final String[] OBJECT_CLASSES = {
    "ItemEntity", "AbstractMinecart", "AbstractBoat", "Boat", "PrimedTnt", "FallingBlockEntity",
    "EndCrystal", "ExperienceOrb", "MinecartTNT",
  };

  /** Grabbable objects, recognized by the name of their class or of one of its parent classes. */
  private static boolean grabbableObject(Entity e) {
    return objectCache.computeIfAbsent(e.getClass(), c -> {
      for (Class<?> k = c; k != null; k = k.getSuperclass()) {
        for (String name : OBJECT_CLASSES) {
          if (k.getSimpleName().equals(name)) return true;
        }
      }
      return false;
    });
  }

  private static final Map<Class<?>, Boolean> projectileCache = new HashMap<>();

  /** Projectile = its class inherits from Projectile (readable name: game not obfuscated). */
  private static boolean projectile(Entity e) {
    return projectileCache.computeIfAbsent(e.getClass(), c -> {
      for (Class<?> k = c; k != null; k = k.getSuperclass()) {
        if (k.getSimpleName().equals("Projectile")) return true;
      }
      return false;
    });
  }

  /** Monster = its class inherits from Monster or implements Enemy (readable names: game not obfuscated). */
  private static boolean hostile(Entity e) {
    return hostileCache.computeIfAbsent(e.getClass(), c -> {
      for (Class<?> k = c; k != null; k = k.getSuperclass()) {
        if (k.getSimpleName().equals("Monster")) return true;
        for (Class<?> i : k.getInterfaces()) {
          if (i.getSimpleName().equals("Enemy")) return true;
        }
      }
      return false;
    });
  }

  private static void write(String text) {
    if (!ShmLink.needFile(ShmLink.MOBS, ShmLink.write(ShmLink.MOBS, text))) return;
    Path tmp = folder.resolve("mobs.tmp");
    Path target = folder.resolve("mobs.txt");
    try {
      Files.writeString(tmp, text, StandardCharsets.US_ASCII);
      try {
        Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
      } catch (AtomicMoveNotSupportedException e) {
        Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING);
      }
    } catch (IOException e) {
      // GMod may be reading the file: retry on the next pass
    }
  }
}
