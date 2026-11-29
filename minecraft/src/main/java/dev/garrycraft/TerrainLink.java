package dev.garrycraft;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.AtomicMoveNotSupportedException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.StandardCopyOption;
import java.util.Arrays;
import java.util.Locale;
import net.minecraft.client.Minecraft;
import net.minecraft.core.BlockPos;
import net.minecraft.world.level.Level;
import net.minecraft.world.phys.shapes.CollisionContext;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Step 3: sends Garry's Mod the solid blocks around the player, so that GMod objects
 * fall onto the real Minecraft terrain and are hidden behind its walls.
 *
 * <p>File garrysmod/data/garrycraft/terrain.txt, rewritten only when the zone or its blocks
 * change (at most 4 times per second):
 *
 * <pre>
 * GT1 seq ox oy oz minX minY minZ sizeX sizeY sizeZ
 * 0110... (sizeX * sizeY * sizeZ characters, '1' = full block, '5' partial or transparent solid,
 *         '2' water, '3' lava, '4' fire,
 *         '0' everything else; x then z then y slowest)
 * </pre>
 *
 * (ox, oy, oz) is the session origin: the block where the camera was at the start. GMod places
 * that block at a fixed point of its map; everything else follows from it.
 */
public final class TerrainLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  static final int RADIUS = 32; // blocks around the player, horizontally (beyond: FarTerrainLink)
  static final int BELOW = 24, ABOVE = 24; // blocks below and above the camera
  private static final int LAYERS_PER_FRAME = 6; // layers read per frame (no stutter)
  static final int SX = RADIUS * 2 + 1, SY = BELOW + ABOVE + 1, SZ = RADIUS * 2 + 1;

  private static final int RECENTER = 4;
  // Vertically, the zone only moves after 10 blocks: a vertical re-centering rebuilds the whole
  // GMod terrain (and disturbed the objects resting on it, such as vehicles).
  private static final int RECENTER_Y = 10;
  private static int centerX, centerY, centerZ;
  private static Path folder;
  private static Level lastLevel;
  private static boolean hasOrigin;
  static int ox, oy, oz;
  private static long seq, nextScan;
  private static int lastMinX = Integer.MIN_VALUE, lastMinY, lastMinZ;
  /** Detailed zone currently sent to GMod (Integer.MIN_VALUE: none). */
  static volatile int nearMinX = Integer.MIN_VALUE, nearMinZ;
  private static final byte[] cells = new byte[SX * SY * SZ];
  private static final byte[] previous = new byte[SX * SY * SZ];
  private static boolean pendingWrite, errorLogged;
  private static int scanLayer = -1; // layer being read, -1: no pass in progress
  private static int passMinX, passMinY, passMinZ;
  // Shapes of partial blocks (fences, slabs, stairs, doors...): "index x0 y0 z0 x1 y1 z1"
  // in sixteenths of a block, several boxes separated by ";". GMod uses them to hide its
  // objects behind the real shape of the block, not behind a whole cube.
  private static StringBuilder shapes = new StringBuilder(), previousShapes = new StringBuilder();

  private TerrainLink() {}

  static void init(Path gmodFolder) {
    folder = gmodFolder;
  }

  static boolean hasOrigin() {
    return hasOrigin;
  }

  /** On the render thread, every frame, with the camera position. */
  static void tick(double camX, double camY, double camZ) {
    if (folder == null) return;
    Minecraft mc = Minecraft.getInstance();
    Level level = mc.level;
    if (level == null) return;
    int cx = (int) Math.floor(camX), cy = (int) Math.floor(camY), cz = (int) Math.floor(camZ);
    if (level != lastLevel) {
      // New world (or dimension): new origin, and GMod starts over.
      lastLevel = level;
      ox = cx; oy = cy; oz = cz;
      hasOrigin = true;
      lastMinX = Integer.MIN_VALUE;
      nearMinX = Integer.MIN_VALUE;
      scanLayer = -1;
      FarTerrainLink.reset();
      LOG.info("[GarryCraft] Terrain origin: block ({}, {}, {})", ox, oy, oz);
    }
    try {
      if (scanLayer < 0) {
        long now = System.nanoTime();
        if (now < nextScan) return;
        nextScan = now + 250_000_000L;
        // The zone stays in place as long as the camera does not move more than 4 blocks away from its
        // center: GMod does not rebuild its terrain at every step.
        if (lastMinX == Integer.MIN_VALUE
            || Math.abs(cx - centerX) > RECENTER || Math.abs(cy - centerY) > RECENTER_Y
            || Math.abs(cz - centerZ) > RECENTER) {
          centerX = cx; centerY = cy; centerZ = cz;
        }
        passMinX = centerX - RADIUS;
        passMinY = centerY - BELOW;
        passMinZ = centerZ - RADIUS;
        scanLayer = 0;
        shapes = new StringBuilder();
      }
      // A few layers per frame: the zone (65 x 49 x 65 blocks) is read in a few frames.
      int until = Math.min(SY, scanLayer + LAYERS_PER_FRAME);
      scan(level, passMinX, passMinY, passMinZ, scanLayer, until);
      scanLayer = until;
      if (scanLayer < SY) return;
      scanLayer = -1;
      int minX = passMinX, minY = passMinY, minZ = passMinZ;
      boolean moved = minX != lastMinX || minY != lastMinY || minZ != lastMinZ;
      boolean shapesChanged = !shapes.toString().contentEquals(previousShapes);
      if (moved || pendingWrite || shapesChanged || !Arrays.equals(cells, previous)) {
        pendingWrite = !write(minX, minY, minZ);
        if (!pendingWrite) {
          System.arraycopy(cells, 0, previous, 0, cells.length);
          previousShapes = shapes;
          lastMinX = minX; lastMinY = minY; lastMinZ = minZ;
          nearMinZ = minZ;
          nearMinX = minX;
        }
      }
    } catch (Throwable t) {
      scanLayer = -1;
      if (!errorLogged) {
        errorLogged = true;
        LOG.error("[GarryCraft] Could not read the terrain", t);
      }
    }
  }

  private static void scan(Level level, int minX, int minY, int minZ, int fromY, int toY) {
    var pos = new BlockPos.MutableBlockPos();
    int i = fromY * SX * SZ;
    for (int y = fromY; y < toY; y++) {
      for (int z = 0; z < SZ; z++) {
        for (int x = 0; x < SX; x++) {
          pos.set(minX + x, minY + y, minZ + z);
          var state = level.getBlockState(pos);
          // The barriers placed for GMod objects are not part of the terrain.
          boolean solid = !BarrierLink.isOurs(pos.asLong()) && !state.isAir()
              && !state.getCollisionShape(level, pos, CollisionContext.empty()).isEmpty();
          // '1': full, opaque cube (collision AND masking of GMod objects); '5': solid but
          // partial or transparent (fence, slab, stairs, door, glass pane, leaves...):
          // collision only, it hides nothing behind it.
          byte code;
          if (!solid) code = liquid(state);
          else if (state.canOcclude() && state.isCollisionShapeFullBlock(level, pos)) code = (byte) '1';
          else code = (byte) '5';
          if (code == '5' && hides(state)) addShape(i, state.getShape(level, pos));
          cells[i++] = code;
        }
      }
    }
  }

  /** Partial block that hides what is behind it (not a glass pane, ice or bars). */
  private static boolean hides(net.minecraft.world.level.block.state.BlockState state) {
    String n = state.getBlock().getClass().getSimpleName();
    return !(n.contains("Glass") || n.contains("Ice") || n.contains("Pane") || n.contains("Bars")
        || n.contains("Barrier"));
  }

  private static void addShape(int index, net.minecraft.world.phys.shapes.VoxelShape shape) {
    if (shape.isEmpty()) return;
    shapes.append(index).append(' ');
    boolean first = true;
    for (var b : shape.toAabbs()) {
      if (!first) shapes.append(';');
      first = false;
      shapes.append(Math.round(b.minX * 16)).append(' ').append(Math.round(b.minY * 16)).append(' ')
          .append(Math.round(b.minZ * 16)).append(' ').append(Math.round(b.maxX * 16)).append(' ')
          .append(Math.round(b.maxY * 16)).append(' ').append(Math.round(b.maxZ * 16));
    }
    shapes.append('\n');
  }

  /**
   * Non-solid cell: '2' water, '3' lava, '4' fire, '0' air or other. Read from the
   * class names (WaterFluid, LavaFluid, FireBlock...), which do not change between versions.
   */
  private static byte liquid(net.minecraft.world.level.block.state.BlockState state) {
    var fluid = state.getFluidState();
    if (!fluid.isEmpty()) {
      String n = fluid.getType().getClass().getName();
      if (n.contains("Water")) return (byte) '2';
      if (n.contains("Lava")) return (byte) '3';
    }
    if (state.isAir()) return (byte) '0';
    String b = state.getBlock().getClass().getSimpleName();
    if (b.contains("Fire") && !b.contains("Campfire")) return (byte) '4';
    return (byte) '0';
  }

  /** Writes to a temporary file then renames it: GMod never reads a half-written file. */
  private static boolean write(int minX, int minY, int minZ) {
    String header = String.format(Locale.ROOT, "GT1 %d %d %d %d %d %d %d %d %d %d\n",
        ++seq, ox, oy, oz, minX, minY, minZ, SX, SY, SZ);
    byte[] head = header.getBytes(StandardCharsets.US_ASCII);
    byte[] tail = shapes.toString().getBytes(StandardCharsets.US_ASCII);
    byte[] all = new byte[head.length + cells.length + 1 + tail.length];
    System.arraycopy(head, 0, all, 0, head.length);
    System.arraycopy(cells, 0, all, head.length, cells.length);
    all[head.length + cells.length] = '\n';
    System.arraycopy(tail, 0, all, head.length + cells.length + 1, tail.length);
    if (!ShmLink.needFile(ShmLink.TERRAIN, ShmLink.write(ShmLink.TERRAIN, all))) return true;
    Path tmp = folder.resolve("terrain.tmp");
    Path target = folder.resolve("terrain.txt");
    try {
      Files.write(tmp, all);
      try {
        Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
      } catch (AtomicMoveNotSupportedException e) {
        Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING);
      }
      return true;
    } catch (IOException e) {
      return false; // GMod may be reading the file: retry on the next pass
    }
  }
}
