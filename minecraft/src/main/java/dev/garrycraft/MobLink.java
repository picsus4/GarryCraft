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
 * Étape 10 : les mobs Minecraft existent aussi dans GMod (boîtes invisibles) : les objets lancés
 * les percutent, les véhicules les écrasent, les PNJ de GMod les combattent.
 *
 * <p>Fichier garrysmod/data/garrycraft/mobs.txt, réécrit 20 fois par seconde :
 *
 * <pre>
 * GM1 seq
 * id type x y z largeur hauteur hostile genre     (genre : m = mob, o = objet attrapable)
 * P id type x y z vx vy vz
 * ...
 * </pre>
 *
 * (x, y, z) = position des pieds en blocs ; hostile = 1 pour les monstres. Les lignes « P » sont
 * les projectiles (flèches, tridents, boules de feu, boules de neige...) : GMod regarde ce qu'ils
 * traversent entre deux mises à jour et blesse ou pousse ses objets et ses PNJ.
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
    // Canal mémoire : à chaque image (au plus 240 fois par seconde), positions interpolées comme
    // à l'écran ; sinon 20 fois par seconde.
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
        var pos = e.getPosition(pt); // position affichée à cette image
        // Doubles invisibles des PNJ de GMod (voir ProxyLink) : déjà présents dans GMod.
        if (e.isInvisible() && e.getClass().getSimpleName().equals("IronGolem")) continue;
        if (!(e instanceof LivingEntity)) {
          var v = e.getDeltaMovement();
          boolean isProjectile = projectile(e);
          if (isProjectile) {
            sb.append(String.format(Locale.ROOT, "P %d %s %.3f %.3f %.3f %.3f %.3f %.3f\n",
                e.getId(), e.getClass().getSimpleName(), pos.x, pos.y, pos.z, v.x, v.y, v.z));
          }
          // Objets que le Physgun et le Gravity Gun peuvent attraper : objets au sol, wagonnets,
          // bateaux, TNT allumée, blocs qui tombent... et flèches plantées (immobiles).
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
        LOG.error("[GarryCraft] Envoi des mobs à GMod impossible", t);
      }
    }
  }

  private static final Map<Class<?>, Boolean> objectCache = new HashMap<>();
  private static final String[] OBJECT_CLASSES = {
    "ItemEntity", "AbstractMinecart", "AbstractBoat", "Boat", "PrimedTnt", "FallingBlockEntity",
    "EndCrystal", "ExperienceOrb", "MinecartTNT",
  };

  /** Objets attrapables, reconnus au nom de leur classe ou de l'une de ses classes parentes. */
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

  /** Projectile = sa classe hérite de Projectile (nom lisible : jeu non obscurci). */
  private static boolean projectile(Entity e) {
    return projectileCache.computeIfAbsent(e.getClass(), c -> {
      for (Class<?> k = c; k != null; k = k.getSuperclass()) {
        if (k.getSimpleName().equals("Projectile")) return true;
      }
      return false;
    });
  }

  /** Monstre = sa classe hérite de Monster ou implémente Enemy (noms lisibles : jeu non obscurci). */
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
      // GMod lit peut-être le fichier : on réessaie au prochain passage
    }
  }
}
