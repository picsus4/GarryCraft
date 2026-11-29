package dev.garrycraft;

import java.io.IOException;
import java.io.RandomAccessFile;
import java.lang.reflect.Method;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardOpenOption;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Optional;
import java.util.Set;
import java.util.UUID;
import net.minecraft.client.Minecraft;
import net.minecraft.core.BlockPos;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.world.damagesource.DamageSource;
import net.minecraft.world.entity.Entity;
import net.minecraft.world.entity.player.Player;
import net.minecraft.world.level.Level;
import net.minecraft.world.level.block.Block;
import net.minecraft.world.level.block.Blocks;
import net.minecraft.world.level.block.state.BlockState;
import net.minecraft.world.phys.AABB;
import net.minecraft.world.phys.Vec3;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Step 9: Garry's Mod actions affect the real Minecraft world, and vice versa.
 *
 * <ul>
 *   <li>Reads garrysmod/data/garrycraft/events.txt (written by GMod): explosions and shots, applied
 *       by the integrated server of the single-player game (real explosions, mobs hit, glass broken).
 *   <li>Writes garrysmod/data/garrycraft/mc_events.txt: TNT and creeper explosions near the
 *       player, so that GMod throws its objects.
 * </ul>
 */
public final class EventLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  private static final long MAX_OUT = 64 * 1024;

  private static Path inFile, outFile;
  private static String inSession;
  private static long inOffset = -1;
  private static long nextPoll;
  private static boolean multiplayerLogged, errorLogged, explodeLogged;
  private static long outSeq, outSize;

  private EventLink() {}

  static void init(Path folder) {
    inFile = folder.resolve("events.txt");
    outFile = folder.resolve("mc_events.txt");
    newOutSession();
  }

  /** On the render thread, every frame. */
  static void tick() {
    if (inFile == null) return;
    long now = System.nanoTime();
    // With the memory channel, GMod's orders are read every frame; otherwise 20 times per second.
    boolean slow = now >= nextPoll;
    if (!slow && !ShmLink.gmodAlive()) return;
    if (slow) nextPoll = now + 50_000_000L;
    try {
      readGmodEvents();
      if (slow) {
        watchExplosives();
        syncHealth();
      }
    } catch (Throwable t) {
      if (!errorLogged) {
        errorLogged = true;
        LOG.error("[GarryCraft] GMod <-> Minecraft events: error", t);
      }
    }
  }

  /** Player health: checked on the server thread (HealthSync), 20 times per second. */
  private static void syncHealth() {
    Minecraft mc = Minecraft.getInstance();
    MinecraftServer server = mc.getSingleplayerServer();
    if (server == null || mc.player == null || mc.level == null) return;
    var dimension = mc.level.dimension();
    server.execute(() -> {
      // GMod lights turned off if GMod stops sending news.
      ServerLevel lvl = server.getLevel(dimension);
      if (lvl != null) GlowLink.checkTimeout(lvl);
    });
    if (!ShmLink.gmodAlive() && !Overlay.isAttached()) return;
    UUID id = mc.player.getUUID();
    server.execute(() -> HealthSync.check(server, id));
  }

  // ---- GMod -> Minecraft --------------------------------------------------------------------

  private static void readGmodEvents() throws IOException {
    // Shared memory (GMod module) if possible, otherwise the file: same content.
    byte[] all = ShmLink.readFromGmod(ShmLink.EVENTS);
    if (all == null) {
      if (!Files.exists(inFile)) return;
      all = Files.readAllBytes(inFile);
    }
    List<String> lines = new ArrayList<>();
    int nl = -1;
    for (int i = 0; i < all.length; i++) {
      if (all[i] == '\n') { nl = i; break; }
    }
    if (nl < 0) return;
    String header = new String(all, 0, nl, StandardCharsets.US_ASCII).replace("\r", "");
    if (!header.startsWith("GE1 ")) return;
    long length = all.length;
    long headerEnd = nl + 1;
    if (!header.equals(inSession)) {
      // First pass: old events are ignored. New session: everything is read.
      inOffset = inSession == null ? length : headerEnd;
      inSession = header;
    }
    if (length < inOffset) inOffset = headerEnd;
    if (length == inOffset) return;
    int from = (int) inOffset;
    int last = -1;
    for (int i = all.length - 1; i >= from; i--) {
      if (all[i] == '\n') { last = i; break; }
    }
    if (last < 0) return; // line not finished yet
    inOffset = last + 1;
    for (String line : new String(all, from, last - from, StandardCharsets.US_ASCII).split("\n")) {
      if (!line.isBlank()) lines.add(line.trim());
    }
    if (lines.isEmpty()) return;

    Minecraft mc = Minecraft.getInstance();
    MinecraftServer server = mc.getSingleplayerServer();
    if (server == null || mc.level == null || mc.player == null) {
      if (!multiplayerLogged) {
        multiplayerLogged = true;
        LOG.warn("[GarryCraft] Not a single-player game: GMod actions cannot change this world");
      }
      return;
    }
    var dimension = mc.level.dimension();
    UUID playerId = mc.player.getUUID();
    server.execute(() -> {
      ServerLevel level = server.getLevel(dimension);
      if (level == null) return;
      GmodHealth.applyingGmodEvent = true;
      try {
        for (String line : lines) {
          try {
            apply(server, level, playerId, line.split(" "));
          } catch (Throwable t) {
            if (!errorLogged) {
              errorLogged = true;
              LOG.error("[GarryCraft] Unreadable GMod event: {}", line, t);
            }
          }
        }
      } finally {
        GmodHealth.applyingGmodEvent = false;
      }
    });
  }

  private static void apply(MinecraftServer server, ServerLevel level, UUID playerId, String[] f) {
    if (f.length >= 6 && f[1].equals("X")) {
      explode(server, level, d(f[2]), d(f[3]), d(f[4]), (float) d(f[5]));
    } else if (f.length >= 11 && f[1].equals("B")) {
      bullet(level, new Vec3(d(f[2]), d(f[3]), d(f[4])), new Vec3(d(f[5]), d(f[6]), d(f[7])),
          (float) d(f[8]), d(f[9]), f[10].equals("1"), playerId);
    } else if (f.length >= 9 && f[1].equals("T")) {
      // Mob held with the Physgun or the Gravity Gun: moved to where GMod holds it, then dropped or launched
      // with the given velocity (blocks per tick).
      Entity target = level.getEntity(Integer.parseInt(f[2]));
      if (target == null || !target.isAlive()) return;
      double vx = d(f[6]), vy = d(f[7]), vz = d(f[8]);
      teleport(target, d(f[3]), d(f[4]), d(f[5]));
      target.setDeltaMovement(new Vec3(vx, vy, vz));
      boolean released = vx != 0 || vy != 0 || vz != 0;
      if (!released) target.resetFallDistance();
      markMoved(target);
    } else if (f.length >= 6 && f[1].equals("K")) {
      // Broken GMod object: Minecraft breaking particles and sound, depending on its material.
      BlockPos pos = new BlockPos((int) Math.floor(d(f[2])), (int) Math.floor(d(f[3])),
          (int) Math.floor(d(f[4])));
      BlockState look = switch (f[5]) {
        case "wood" -> Blocks.OAK_PLANKS.defaultBlockState();
        case "metal" -> Blocks.IRON_BLOCK.defaultBlockState();
        case "glass" -> Blocks.GLASS.defaultBlockState();
        default -> Blocks.STONE.defaultBlockState();
      };
      blockBreakEffect(level, pos, look); // particles + block break sound
    } else if (f.length >= 6 && f[1].equals("F")) {
      // Burning object or NPC in GMod: fire starts on an air cell resting on a solid block,
      // within the given radius; it then spreads by itself (wood, leaves, wool...).
      double cx = d(f[2]), cy = d(f[3]), cz = d(f[4]), r = d(f[5]);
      var rnd = level.getRandom();
      for (int attempt = 0; attempt < 8; attempt++) {
        int x = (int) Math.floor(cx + (rnd.nextDouble() * 2 - 1) * r);
        int z = (int) Math.floor(cz + (rnd.nextDouble() * 2 - 1) * r);
        for (int dy = 1; dy >= -1; dy--) {
          BlockPos pos = new BlockPos(x, (int) Math.floor(cy) + dy, z);
          BlockPos below = pos.below();
          if (level.getBlockState(pos).isAir() && !BarrierLink.isOurs(pos.asLong())
              && !level.getBlockState(below).getCollisionShape(level, below).isEmpty()) {
            level.setBlock(pos, Blocks.FIRE.defaultBlockState(), 3);
            return;
          }
        }
      }
    } else if (f.length >= 6 && f[1].equals("D")) {
      // Physgun / Gravity Gun on a block: it is removed from the world and becomes a physics cube in
      // GMod (answer "BD request x y z name", or "-" if this block cannot be taken).
      BlockPos pos = new BlockPos(Integer.parseInt(f[2]), Integer.parseInt(f[3]), Integer.parseInt(f[4]));
      String request = f[5];
      BlockState state = level.getBlockState(pos);
      String name = blockName(state);
      float hardness = state.getDestroySpeed(level, pos);
      boolean ok = name != null && !state.isAir() && !BarrierLink.isOurs(pos.asLong())
          && state.getFluidState().isEmpty() && level.getBlockEntity(pos) == null
          && hardness >= 0 && hardness < 50 && !state.getCollisionShape(level, pos).isEmpty()
          && Textures.exportBlock(name);
      if (ok) level.setBlock(pos, Blocks.AIR.defaultBlockState(), 3);
      sendToGmod(String.format(java.util.Locale.ROOT, "BD %s %d %d %d %s", request, pos.getX(),
          pos.getY(), pos.getZ(), ok ? name : "-"));
    } else if (f.length >= 6 && f[1].equals("P")) {
      // GMod block back at rest: it becomes a Minecraft block again (if there is room).
      BlockPos pos = new BlockPos(Integer.parseInt(f[2]), Integer.parseInt(f[3]), Integer.parseInt(f[4]));
      BlockState there = level.getBlockState(pos);
      boolean free = there.isAir() || BarrierLink.isOurs(pos.asLong()) || !there.getFluidState().isEmpty();
      if (free && f[5].matches("[a-z0-9_]+")) {
        command(server, "setblock " + pos.getX() + " " + pos.getY() + " " + pos.getZ() + " minecraft:" + f[5]);
      } else if (f[5].matches("[a-z0-9_]+")) {
        // No room: it drops as an item to pick up.
        command(server, String.format(java.util.Locale.ROOT,
            "summon item %d %d %d {Item:{id:\"minecraft:%s\",count:1}}", pos.getX(), pos.getY() + 1,
            pos.getZ(), f[5]));
      }
    } else if (f.length >= 6 && f[1].equals("I")) {
      // GMod block broken with a pickaxe: it drops as an item to pick up, like a block.
      if (f[5].matches("[a-z0-9_]+")) {
        command(server, String.format(java.util.Locale.ROOT,
            "summon item %.2f %.2f %.2f {Item:{id:\"minecraft:%s\",count:1}}", d(f[2]), d(f[3]), d(f[4]), f[5]));
      }
    } else if (f.length >= 3 && (f[1].equals("GI") || f[1].equals("GT"))) {
      // GMod object picked up (GI): a "GMod: name" paper that keeps the model in its data.
      // Object put back (GT): one copy of that paper is removed from the inventory.
      String model = f[2];
      if (!model.matches("[A-Za-z0-9_./-]+")) return;
      String item = "minecraft:paper[minecraft:custom_data={garrycraft_model:\"" + model + "\"}]";
      if (f[1].equals("GI")) {
        command(server, "give @a " + item + " 1");
        nameGmodItems(level, playerId);
      } else {
        command(server, "clear @a " + item + " 1");
      }
    } else if (f.length >= 3 && f[1].equals("GB")) {
      // Detached Minecraft block, picked up: it becomes the block item again.
      if (f[2].matches("[a-z0-9_]+")) command(server, "give @a minecraft:" + f[2] + " 1");
    } else if (f.length >= 4 && f[1].equals("G")) {
      // Mob held with the Physgun or the Gravity Gun: light blue glowing outline (Minecraft
      // glowing effect, colored by a team), removed when it is dropped.
      Entity target = level.getEntity(Integer.parseInt(f[2]));
      if (target == null) return;
      boolean on = f[3].equals("1");
      if (on && !glowTeamReady) {
        glowTeamReady = true;
        command(server, "team add garrycraft_physgun");
        command(server, "team modify garrycraft_physgun color aqua");
      }
      String id = target.getStringUUID();
      command(server, on ? "team join garrycraft_physgun " + id : "team leave " + id);
      target.setGlowingTag(on);
    } else if (f.length >= 2 && f[1].equals("LS")) {
      // GMod lights: invisible light blocks in Minecraft.
      GlowLink.apply(level, f);
    } else if (f.length >= 3 && f[1].equals("HS")) {
      // GMod player health changed (weapons mode, death, respawn): same health here.
      HealthSync.fromGmod(server, playerId, d(f[2]));
    } else if (f.length >= 3 && f[1].equals("M")) {
      // The player takes a hit in GMod (zombie claws, stunstick, fire...): it is felt here.
      Player player = level.getPlayerByUUID(playerId);
      if (player != null && player.isAlive()) {
        hurt(player, level, level.damageSources().generic(), (float) d(f[2]));
      }
    } else if (f.length >= 7 && f[1].equals("H")) {
      // Hit taken in GMod by a mob box: thrown object, vehicle, NPC claws...
      Entity target = level.getEntity(Integer.parseInt(f[2]));
      if (target == null || !target.isAlive()) return;
      Player attacker = f[4].equals("1") ? level.getPlayerByUUID(playerId) : null;
      DamageSource source = attacker != null
          ? level.damageSources().playerAttack(attacker)
          : level.damageSources().generic();
      hurt(target, level, source, (float) d(f[3]));
      target.push(d(f[5]), d(f[6]) + 0.1, f.length >= 8 ? d(f[7]) : 0);
    }
  }

  private static double d(String s) {
    return Double.parseDouble(s);
  }

  // Explosion: Level.explode(Entity, x, y, z, power, ExplosionInteraction.TNT), found through
  // reflection (its signature changes between versions); otherwise a summoned TNT that explodes right away.
  private static Method explodeMethod;
  private static Object tntInteraction;
  private static boolean explodeSearched;

  private static void explode(MinecraftServer server, ServerLevel level, double x, double y, double z,
      float power) {
    if (!explodeSearched) {
      explodeSearched = true;
      search:
      for (Class<?> c = level.getClass(); c != null; c = c.getSuperclass()) {
        for (Method m : c.getDeclaredMethods()) {
          Class<?>[] p = m.getParameterTypes();
          if (!m.getName().equals("explode") || p.length != 6 || p[1] != double.class
              || p[2] != double.class || p[3] != double.class || p[4] != float.class || !p[5].isEnum()) {
            continue;
          }
          for (Object k : p[5].getEnumConstants()) {
            if (((Enum<?>) k).name().equals("TNT")) {
              m.setAccessible(true);
              explodeMethod = m;
              tntInteraction = k;
              break search;
            }
          }
        }
      }
      LOG.info("[GarryCraft] GMod -> Minecraft explosions: {}",
          explodeMethod != null ? "Level.explode" : "/summon tnt command");
    }
    if (explodeMethod != null) {
      try {
        explodeMethod.invoke(level, null, x, y, z, power, tntInteraction);
        return;
      } catch (Throwable t) {
        if (!explodeLogged) {
          explodeLogged = true;
          LOG.warn("[GarryCraft] Level.explode failed, falling back to /summon tnt", t);
        }
        explodeMethod = null;
      }
    }
    command(server, String.format(Locale.ROOT, "summon tnt %.2f %.2f %.2f {fuse:0}", x, y, z));
  }

  private static void command(MinecraftServer server, String cmd) {
    try {
      Object source = call(server, "createCommandSourceStack");
      try {
        source = call(source, "withSuppressedOutput"); // nothing in the chat
      } catch (Exception ignored) {
        // never mind: the command may show up for operators
      }
      Object commands = call(server, "getCommands");
      for (Method m : commands.getClass().getMethods()) {
        if (m.getName().equals("performPrefixedCommand") && m.getParameterCount() == 2) {
          m.invoke(commands, source, cmd);
          return;
        }
      }
    } catch (Throwable t) {
      if (!explodeLogged) {
        explodeLogged = true;
        LOG.warn("[GarryCraft] Command failed: {}", cmd, t);
      }
    }
  }

  private static Object call(Object target, String name, Object... args) throws Exception {
    for (Class<?> c = target.getClass(); c != null; c = c.getSuperclass()) {
      for (Method m : c.getDeclaredMethods()) {
        if (m.getName().equals(name) && m.getParameterCount() == args.length) {
          m.setAccessible(true);
          return m.invoke(target, args);
        }
      }
    }
    throw new NoSuchMethodException(name);
  }

  /**
   * A GMod bullet: travels through the Minecraft world, breaks the fragile blocks (glass, leaves,
   * plants) it goes through, stops at the first solid block or the first being hit.
   */
  private static void bullet(ServerLevel level, Vec3 from, Vec3 dir, float damage, double distance,
      boolean byPlayer, UUID playerId) {
    Vec3 d = dir.normalize();
    double max = Math.min(distance, 96);
    var pos = new BlockPos.MutableBlockPos();
    List<BlockPos> fragile = new ArrayList<>();
    List<Double> fragileAt = new ArrayList<>();
    double blockHit = max;
    BlockState hitState = null;
    Vec3 hitPoint = null;
    long lastCell = Long.MIN_VALUE;
    for (double t = 0; t <= max; t += 0.05) {
      Vec3 p = from.add(d.scale(t));
      pos.set(Math.floor(p.x), Math.floor(p.y), Math.floor(p.z));
      long cell = pos.asLong();
      if (cell == lastCell) continue;
      lastCell = cell;
      BlockState state = level.getBlockState(pos);
      if (state.isAir()) continue;
      float hardness = state.getDestroySpeed(level, pos);
      if (hardness >= 0 && hardness <= 0.3f) { // glass, leaves, flowers, tall grass, torches...
        fragile.add(pos.immutable());
        fragileAt.add(t);
        continue;
      }
      if (!state.getCollisionShape(level, pos).isEmpty()) {
        blockHit = t;
        hitState = state;
        hitPoint = p;
        break;
      }
    }

    Vec3 end = from.add(d.scale(blockHit));
    Entity target = null;
    double targetAt = blockHit;
    for (Entity e : level.getEntities((Entity) null, new AABB(from, end).inflate(1.0),
        e -> e.isAlive() && e.isPickable())) {
      if (byPlayer && e.getUUID().equals(playerId)) continue; // the player does not shoot themselves
      Optional<Vec3> hit = e.getBoundingBox().inflate(0.1).clip(from, end);
      if (hit.isPresent()) {
        double at = from.distanceTo(hit.get());
        if (at < targetAt) {
          targetAt = at;
          target = e;
        }
      }
    }

    for (int i = 0; i < fragile.size(); i++) {
      if (fragileAt.get(i) < targetAt) level.destroyBlock(fragile.get(i), true);
    }
    if (target == null && hitState != null) {
      // Impact on a block: its particles, right in front of the face that was hit.
      blockParticles(level, hitPoint.x - d.x * 0.1, hitPoint.y - d.y * 0.1, hitPoint.z - d.z * 0.1,
          hitState, 8);
    }
    if (target != null) {
      Player shooter = byPlayer ? level.getPlayerByUUID(playerId) : null;
      DamageSource source = shooter != null
          ? level.damageSources().playerAttack(shooter)
          : level.damageSources().generic();
      hurt(target, level, source, damage);
      target.push(d.x * 0.25, 0.08, d.z * 0.25);
    }
  }

  private static Object blockParticleType;
  private static java.lang.reflect.Constructor<?> blockParticleOption;
  private static Method sendParticles;
  private static boolean particlesSearched;

  /**
   * Block particles (as when hitting it): ServerLevel.sendParticles(new
   * BlockParticleOption(ParticleTypes.BLOCK, state), x, y, z, count, ...). Through reflection, since these
   * signatures change between versions.
   */
  private static void blockParticles(ServerLevel level, double x, double y, double z, BlockState state,
      int count) {
    if (!particlesSearched) {
      particlesSearched = true;
      try {
        Class<?> types = Class.forName("net.minecraft.core.particles.ParticleTypes");
        blockParticleType = types.getField("BLOCK").get(null);
        Class<?> option = Class.forName("net.minecraft.core.particles.BlockParticleOption");
        for (var c : option.getConstructors()) {
          Class<?>[] p = c.getParameterTypes();
          if (p.length == 2 && p[0].isInstance(blockParticleType) && p[1].isInstance(state)) {
            blockParticleOption = c;
          }
        }
        for (Method m : level.getClass().getMethods()) {
          Class<?>[] p = m.getParameterTypes();
          if (m.getName().equals("sendParticles") && p.length == 9 && p[1] == double.class
              && p[4] == int.class && p[8] == double.class) {
            sendParticles = m;
            break;
          }
        }
      } catch (Throwable t) {
        LOG.warn("[GarryCraft] Impact particles unavailable", t);
      }
      if (blockParticleOption == null || sendParticles == null) {
        LOG.warn("[GarryCraft] Impact particles unavailable in this version");
      }
    }
    if (blockParticleOption == null || sendParticles == null) return;
    try {
      Object option = blockParticleOption.newInstance(blockParticleType, state);
      sendParticles.invoke(level, option, x, y, z, count, 0.05, 0.05, 0.05, 0.15);
    } catch (Throwable t) {
      sendParticles = null; // do not insist
    }
  }

  private static Method getIdMethod, levelEventMethod;
  private static boolean breakSearched;

  /**
   * Minecraft event 2001 ("block broken"): Level.levelEvent(..., 2001, pos, Block.getId(state)).
   * Through reflection, since the signature may change between versions.
   */
  private static void blockBreakEffect(ServerLevel level, BlockPos pos, BlockState look) {
    if (!breakSearched) {
      breakSearched = true;
      for (Method m : Block.class.getMethods()) {
        if (m.getName().equals("getId") && m.getParameterCount() == 1
            && java.lang.reflect.Modifier.isStatic(m.getModifiers())) {
          getIdMethod = m;
          break;
        }
      }
      for (Method m : level.getClass().getMethods()) {
        Class<?>[] p = m.getParameterTypes();
        if (!m.getName().equals("levelEvent")) continue;
        if (p.length == 3 && p[0] == int.class && p[2] == int.class) levelEventMethod = m;
        if (p.length == 4 && p[1] == int.class && p[3] == int.class && levelEventMethod == null) {
          levelEventMethod = m;
        }
      }
      if (getIdMethod == null || levelEventMethod == null) {
        LOG.warn("[GarryCraft] Minecraft break effect unavailable in this version");
      }
    }
    if (getIdMethod == null || levelEventMethod == null) return;
    try {
      int id = (Integer) getIdMethod.invoke(null, look);
      if (levelEventMethod.getParameterCount() == 3) levelEventMethod.invoke(level, 2001, pos, id);
      else levelEventMethod.invoke(level, null, 2001, pos, id);
    } catch (Throwable t) {
      getIdMethod = null; // do not insist
    }
  }

  /** "block.minecraft.oak_planks" -> "oak_planks" (Minecraft blocks only). */
  static String blockName(BlockState state) {
    String id = state.getBlock().getDescriptionId();
    String prefix = "block.minecraft.";
    return id != null && id.startsWith(prefix) ? id.substring(prefix.length()) : null;
  }

  private static final java.util.regex.Pattern GMOD_MODEL =
      java.util.regex.Pattern.compile("garrycraft_model\\s*:\\s*\"([^\"]+)\"");

  /**
   * Gives a readable name ("GMod: furniturecouch001a") to the GMod object papers that do not have
   * one yet. Through reflection (DataComponents.CUSTOM_NAME, Component.literal): if these names change,
   * the item simply keeps the "Paper" name.
   */
  private static void nameGmodItems(ServerLevel level, UUID playerId) {
    Player player = level.getPlayerByUUID(playerId);
    if (player == null) return;
    try {
      Object nameType = Class.forName("net.minecraft.core.component.DataComponents")
          .getField("CUSTOM_NAME").get(null);
      Method literal = Class.forName("net.minecraft.network.chat.Component").getMethod("literal", String.class);
      var inventory = player.getInventory();
      for (int i = 0; i < inventory.getContainerSize(); i++) {
        var stack = inventory.getItem(i);
        if (stack.isEmpty()) continue;
        String components = String.valueOf(stack.getClass().getMethod("getComponents").invoke(stack));
        var m = GMOD_MODEL.matcher(components);
        if (!m.find() || components.contains("custom_name")) continue;
        String model = m.group(1);
        String shortName = model.substring(model.lastIndexOf('/') + 1).replace(".mdl", "");
        Object text = literal.invoke(null, "GMod: " + shortName);
        for (Method set : stack.getClass().getMethods()) {
          if (set.getName().equals("set") && set.getParameterCount() == 2) {
            set.invoke(stack, nameType, text);
            break;
          }
        }
      }
    } catch (Throwable t) {
      // no name: the paper stays "Paper", it works the same
    }
  }

  private static boolean glowTeamReady;
  private static Method teleportMethod;
  private static boolean teleportSearched;

  /** Entity.teleportTo(x, y, z) (notifies the clients), otherwise setPos. */
  static void teleport(Entity e, double x, double y, double z) {
    if (!teleportSearched) {
      teleportSearched = true;
      for (Method m : Entity.class.getMethods()) {
        Class<?>[] p = m.getParameterTypes();
        if (m.getName().equals("teleportTo") && p.length == 3 && p[0] == double.class
            && p[1] == double.class && p[2] == double.class) {
          teleportMethod = m;
          break;
        }
      }
    }
    try {
      if (teleportMethod != null) {
        teleportMethod.invoke(e, x, y, z);
        return;
      }
    } catch (Throwable t) {
      teleportMethod = null;
    }
    e.setPos(x, y, z);
  }

  /**
   * The new position and velocity go to the screen right away (Minecraft 26.3:
   * Entity.needsSync and Entity.syncVelocity, the old hurtMarked no longer exists).
   */
  private static void markMoved(Entity e) {
    e.needsSync = true;
    e.syncVelocity = true;
  }

  /** Entity.hurtServer(ServerLevel, DamageSource, float): Minecraft 26.3. */
  private static void hurt(Entity e, ServerLevel level, DamageSource source, float amount) {
    try {
      e.hurtServer(level, source, amount);
    } catch (Throwable t) {
      if (!errorLogged) {
        errorLogged = true;
        LOG.error("[GarryCraft] Could not hurt {}", e, t);
      }
    }
  }

  // ---- Minecraft -> GMod --------------------------------------------------------------------

  private record Watched(double x, double y, double z, float power, boolean armed) {}

  private static final Map<Integer, Watched> watched = new HashMap<>();

  /**
   * Spots lit TNT and swelling creepers near the player. When one of them disappears
   * right before exploding, it exploded: GMod is told.
   */
  private static void watchExplosives() {
    Minecraft mc = Minecraft.getInstance();
    Level level = mc.level;
    if (level == null || mc.player == null || !TerrainLink.hasOrigin()) {
      watched.clear();
      return;
    }
    Set<Integer> present = new HashSet<>();
    AABB area = mc.player.getBoundingBox().inflate(48);
    for (Entity e : level.getEntities((Entity) null, area, e -> true)) {
      String type = e.getClass().getSimpleName();
      Watched w = null;
      if (type.equals("PrimedTnt") || type.equals("MinecartTNT")) {
        Object fuse = quiet(e, "getFuse");
        boolean armed = fuse instanceof Number n && n.intValue() >= 0 && n.intValue() <= 3;
        w = new Watched(e.getX(), e.getY() + 0.5, e.getZ(), 4f, armed);
      } else if (type.equals("Creeper")) {
        Object swell = quiet(e, "getSwelling", 1f);
        Object powered = quiet(e, "isPowered");
        boolean armed = swell instanceof Number n && n.floatValue() > 0.75f;
        w = new Watched(e.getX(), e.getY() + 0.8, e.getZ(),
            Boolean.TRUE.equals(powered) ? 6f : 3f, armed);
      }
      if (w != null) {
        watched.put(e.getId(), w);
        present.add(e.getId());
      }
    }
    var it = watched.entrySet().iterator();
    while (it.hasNext()) {
      var entry = it.next();
      if (present.contains(entry.getKey())) continue;
      Watched w = entry.getValue();
      if (w.armed()) {
        sendToGmod(String.format(Locale.ROOT, "X %.2f %.2f %.2f %.1f", w.x(), w.y(), w.z(), w.power()));
      }
      it.remove();
    }
  }

  private static Object quiet(Object target, String name, Object... args) {
    try {
      return call(target, name, args);
    } catch (Throwable t) {
      return null;
    }
  }

  private static boolean shmOut; // the current session is also in the shared memory

  private static void newOutSession() {
    String header = "ME1 " + System.currentTimeMillis() + "\n";
    shmOut = ShmLink.write(ShmLink.MC_EVENTS, header);
    try {
      Files.writeString(outFile, header, StandardCharsets.US_ASCII);
      outSize = header.length();
    } catch (IOException e) {
      outSize = 0;
    }
  }

  static synchronized void sendToGmod(String event) {
    String line = (++outSeq) + " " + event + "\n";
    if (outSize + line.length() > MAX_OUT) newOutSession();
    if (shmOut && !(shmOut = ShmLink.append(ShmLink.MC_EVENTS, line))) {
      ShmLink.write(ShmLink.MC_EVENTS, new byte[0]); // emptied: GMod rereads the file
    }
    try {
      Files.writeString(outFile, line, StandardCharsets.US_ASCII, StandardOpenOption.APPEND);
      outSize += line.length();
      LOG.info("[GarryCraft] Minecraft explosion sent to GMod: {}", event);
    } catch (IOException e) {
      // GMod may be reading the file: the explosion is lost, no big deal
    }
  }
}
