package dev.garrycraft;

import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import net.minecraft.client.Minecraft;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.EntityType;
import net.minecraft.world.entity.LivingEntity;
import net.minecraft.world.entity.Mob;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Step 14: Minecraft monsters attack GMod NPCs.
 *
 * <p>GMod writes the position of its NPCs into garrysmod/data/garrycraft/npcs.txt:
 *
 * <pre>
 * GN1 seq
 * npcId x y z height
 * </pre>
 *
 * For each one, the mod places a "double" in Minecraft: an iron golem without AI,
 * invisible and silent, that zombies, skeletons and spiders target on their own.
 * When a monster hurts it, the damage is sent to GMod (mc_events.txt "N npcId damage
 * kind") and the double is healed. If Minecraft is closed mid-game, the doubles (invisible,
 * silent golems without AI) are removed on the next launch.
 */
public final class ProxyLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  private static final String TAG = "garrycraft_double";

  private static Path file;
  private static long nextRead, lastSeq = -1, lastChange;
  private static Object lastServer;
  private static boolean errorLogged, announced, cleaned;
  private static final Map<Integer, Entity> doubles = new HashMap<>(); // server only

  private record Npc(int id, double x, double y, double z) {}

  private ProxyLink() {}

  static void init(Path folder) {
    file = folder.resolve("npcs.txt");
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
      List<Npc> npcs = read(now);
      var dimension = mc.level.dimension();
      var playerId = mc.player.getUUID();
      boolean fresh = server != lastServer;
      lastServer = server;
      server.execute(() -> sync(server.getLevel(dimension), playerId, npcs, fresh));
    } catch (Throwable t) {
      if (!errorLogged) {
        errorLogged = true;
        LOG.error("[GarryCraft] NPC doubles: error", t);
      }
    }
  }

  private static List<Npc> read(long now) {
    List<Npc> list = new ArrayList<>();
    try {
      List<String> lines = ShmLink.readLines(ShmLink.NPCS, file);
      if (lines.isEmpty() || !lines.get(0).startsWith("GN1 ")) return list;
      long seq = Long.parseLong(lines.get(0).substring(4).trim());
      if (seq != lastSeq) {
        lastSeq = seq;
        lastChange = now;
      }
      if (now - lastChange > 2_000_000_000L) return list; // GMod closed: no more doubles
      for (int i = 1; i < lines.size(); i++) {
        String[] v = lines.get(i).trim().split(" ");
        if (v.length < 4) continue;
        list.add(new Npc(Integer.parseInt(v[0]), Double.parseDouble(v[1]), Double.parseDouble(v[2]),
            Double.parseDouble(v[3])));
      }
    } catch (Exception e) {
      // file missing or being written
    }
    return list;
  }

  /** On the integrated server thread. */
  private static void sync(ServerLevel level, java.util.UUID playerId, List<Npc> npcs, boolean fresh) {
    if (level == null) return;
    if (fresh || !cleaned) {
      cleaned = true;
      doubles.clear();
      removeLeftovers(level);
    }
    Map<Integer, Npc> wanted = new HashMap<>();
    for (Npc n : npcs) wanted.put(n.id(), n);

    var it = doubles.entrySet().iterator();
    while (it.hasNext()) {
      var e = it.next();
      Entity d = e.getValue();
      if (!wanted.containsKey(e.getKey()) || d == null || !d.isAlive()) {
        if (d != null && d.isAlive()) d.discard();
        it.remove();
      }
    }
    provokeMonsters(level);
    for (Npc n : npcs) {
      Entity d = doubles.get(n.id());
      if (d == null) {
        d = spawn(level, n);
        if (d == null) continue;
        doubles.put(n.id(), d);
      }
      EventLink.teleport(d, n.x(), n.y(), n.z());
      if (d instanceof LivingEntity living) {
        float max = living.getMaxHealth();
        float lost = max - living.getHealth();
        if (lost > 0.01f) {
          LivingEntity attacker = living.getLastHurtByMob();
          // Only monster hits count: those of the player and explosions are already
          // sent to GMod elsewhere.
          if (attacker != null && !attacker.getUUID().equals(playerId)) {
            String kind = attacker.getClass().getSimpleName().contains("Skeleton")
                || attacker.getClass().getSimpleName().contains("Stray") ? "arrow" : "melee";
            EventLink.sendToGmod(String.format(java.util.Locale.ROOT, "N %d %.2f %s", n.id(), lost, kind));
          }
          living.setHealth(max);
        }
      }
    }
  }

  private static Entity spawn(ServerLevel level, Npc n) {
    try {
      EntityType<?> type = golemType();
      if (type == null) return null;
      Entity e = create(type, level);
      if (e == null) return null;
      e.setPos(n.x(), n.y(), n.z());
      e.setInvisible(true);
      e.setSilent(true);
      e.addTag(TAG);
      if (e instanceof Mob mob) mob.setNoAi(true);
      level.addFreshEntity(e);
      if (!announced) {
        announced = true;
        LOG.info("[GarryCraft] GMod NPC doubles placed: Minecraft monsters can attack them");
      }
      return e;
    } catch (Throwable t) {
      if (!errorLogged) {
        errorLogged = true;
        LOG.error("[GarryCraft] Could not create an NPC double", t);
      }
      return null;
    }
  }

  private static final java.util.Map<Class<?>, Boolean> monsterCache = new java.util.HashMap<>();

  /** Monster = its class inherits from Monster (readable name: game not obfuscated). */
  private static boolean monster(Entity e) {
    return monsterCache.computeIfAbsent(e.getClass(), c -> {
      for (Class<?> k = c; k != null; k = k.getSuperclass()) {
        if (k.getSimpleName().equals("Monster")) return true;
      }
      return false;
    });
  }

  /**
   * An invisible double is almost never spotted by monsters (in Minecraft, an invisible
   * creature is only seen at 7% of the normal distance). So we point it out to them ourselves: every
   * monster within 16 blocks, without a target, targets the closest double.
   */
  private static void provokeMonsters(ServerLevel level) {
    for (Entity d : doubles.values()) {
      if (!(d instanceof LivingEntity target) || !d.isAlive()) continue;
      var area = d.getBoundingBox().inflate(16);
      for (Mob m : level.getEntitiesOfClass(Mob.class, area)) {
        if (!monster(m) || !m.isAlive()) continue;
        LivingEntity current = m.getTarget();
        if (current != null && current.isAlive()) {
          // Already busy: only switch if it targets a double further away than this one.
          if (!isDouble(current) || current.distanceToSqr(m) <= d.distanceToSqr(m)) continue;
        }
        m.setTarget(target);
      }
    }
  }

  private static EntityType<?> golemType;
  private static boolean golemSearched;

  /**
   * The "iron golem" type, looked up among the EntityType constants by its name (the constant
   * name changes between versions); otherwise a villager, which zombies also hunt.
   */
  private static EntityType<?> golemType() {
    if (golemSearched) return golemType;
    golemSearched = true;
    EntityType<?> villager = null;
    for (java.lang.reflect.Field f : EntityType.class.getFields()) {
      if (!java.lang.reflect.Modifier.isStatic(f.getModifiers())) continue;
      if (!EntityType.class.isAssignableFrom(f.getType())) continue;
      String name = f.getName().toUpperCase(java.util.Locale.ROOT);
      try {
        if (name.contains("IRON") && name.contains("GOLEM")) {
          golemType = (EntityType<?>) f.get(null);
          break;
        }
        if (name.equals("VILLAGER")) villager = (EntityType<?>) f.get(null);
      } catch (IllegalAccessException ignored) {
        // next constant
      }
    }
    if (golemType == null) golemType = villager;
    LOG.info("[GarryCraft] NPC doubles: type {}", golemType);
    return golemType;
  }

  /** A GarryCraft double: invisible, silent golem (or villager) without AI. */
  private static boolean isDouble(Entity e) {
    return e.isInvisible() && e.isSilent() && e instanceof Mob mob && mob.isNoAi()
        && golemType != null && e.getType() == golemType;
  }

  /** EntityType.create(Level[, spawn reason]): the signature changes between versions. */
  private static Entity create(EntityType<?> type, ServerLevel level) throws Exception {
    for (Method m : type.getClass().getMethods()) {
      if (!m.getName().equals("create")) continue;
      Class<?>[] p = m.getParameterTypes();
      if (p.length == 1 && p[0].isInstance(level)) return (Entity) m.invoke(type, level);
      if (p.length == 2 && p[0].isInstance(level) && p[1].isEnum()) {
        Object reason = null;
        for (Object k : p[1].getEnumConstants()) {
          String name = ((Enum<?>) k).name();
          if (name.equals("COMMAND") || name.equals("MOB_SUMMONED")) reason = k;
        }
        if (reason == null) reason = p[1].getEnumConstants()[0];
        return (Entity) m.invoke(type, level, reason);
      }
    }
    return null;
  }

  private static void removeLeftovers(ServerLevel level) {
    if (golemType() == null) return;
    int removed = 0;
    List<Entity> old = new ArrayList<>();
    for (Entity e : level.getAllEntities()) {
      if (e != null && isDouble(e)) old.add(e);
    }
    for (Entity e : old) {
      e.discard();
      removed++;
    }
    if (removed > 0) LOG.info("[GarryCraft] {} NPC doubles from a previous game removed", removed);
  }
}
