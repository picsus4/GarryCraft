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
import net.minecraft.world.level.levelgen.Heightmap;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Far terrain: beyond the TerrainLink detailed zone (32 blocks), up to 160 blocks
 * around the player, GMod receives a height map (the top of the ground of each column). GMod
 * objects fall and rest on it, and are hidden behind hills, without freezing.
 *
 * <p>File garrysmod/data/garrycraft/terrain_far.txt (slot 15 of the memory channel):
 *
 * <pre>
 * GH1 seq ox oy oz minX minZ size baseY
 * 3 characters per column (x then z): height of the top of the ground - baseY in hexadecimal (00 to FE),
 *   then '1' ground, '2' water, '3' lava; "FF0" = unknown (detailed zone, chunk not loaded...)
 * </pre>
 *
 * Read with Minecraft's "MOTION_BLOCKING" height map (no blocks to scan), a
 * few rows per frame so that the game is never slowed down.
 */
public final class FarTerrainLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  static final int FAR = 160;
  private static final int SIZE = FAR * 2 + 1;
  private static final int ROWS_PER_FRAME = 24;
  private static final int RECENTER = 16;

  private static Path folder;
  private static final byte[] work = new byte[SIZE * SIZE * 3];
  private static final byte[] published = new byte[SIZE * SIZE * 3];
  private static int row = -1; // -1: no pass in progress
  private static int centerX, centerY, centerZ;
  private static boolean hasCenter;
  private static int passMinX, passMinZ, passBaseY, passNearX, passNearZ, passNearX1, passNearZ1;
  private static int pubMinX = Integer.MIN_VALUE, pubMinZ, pubBaseY;
  private static long seq, nextPass;
  private static boolean errorLogged;
  private static final byte[] HEX = "0123456789ABCDEF".getBytes(StandardCharsets.US_ASCII);

  private FarTerrainLink() {}

  static void init(Path gmodFolder) {
    folder = gmodFolder;
  }

  /** New world: everything is sent again. */
  static void reset() {
    row = -1;
    hasCenter = false;
    pubMinX = Integer.MIN_VALUE;
    nextPass = 0;
  }

  /** On the render thread, every frame. */
  static void tick(double camX, double camY, double camZ) {
    if (folder == null || !TerrainLink.hasOrigin()) return;
    Level level = Minecraft.getInstance().level;
    if (level == null) return;
    try {
      if (row < 0) {
        long now = System.nanoTime();
        if (now < nextPass) return;
        int cx = (int) Math.floor(camX), cy = (int) Math.floor(camY), cz = (int) Math.floor(camZ);
        if (!hasCenter || Math.abs(cx - centerX) > RECENTER || Math.abs(cz - centerZ) > RECENTER
            || Math.abs(cy - centerY) > RECENTER) {
          // Center aligned on 16 blocks: GMod keeps its chunks from one pass to the next.
          centerX = Math.floorDiv(cx, 16) * 16;
          centerZ = Math.floorDiv(cz, 16) * 16;
          centerY = cy;
          hasCenter = true;
        }
        passMinX = centerX - FAR;
        passMinZ = centerZ - FAR;
        passBaseY = centerY - 128;
        // Detailed zone excluded, trimmed to the 16 grid: when it slides by a few blocks,
        // the far terrain does not change (GMod has nothing to rebuild).
        int nx = TerrainLink.nearMinX, nz = TerrainLink.nearMinZ;
        if (nx == Integer.MIN_VALUE) {
          passNearX = Integer.MIN_VALUE;
        } else {
          passNearX = Math.floorDiv(nx + 15, 16) * 16;
          passNearZ = Math.floorDiv(nz + 15, 16) * 16;
          passNearX1 = Math.floorDiv(nx + TerrainLink.SX, 16) * 16;
          passNearZ1 = Math.floorDiv(nz + TerrainLink.SZ, 16) * 16;
        }
        row = 0;
      }
      scanRows(level, Math.min(SIZE, row + ROWS_PER_FRAME));
      if (row >= SIZE) {
        row = -1;
        nextPass = System.nanoTime() + 500_000_000L;
        boolean moved = passMinX != pubMinX || passMinZ != pubMinZ || passBaseY != pubBaseY;
        if (moved || !Arrays.equals(work, published)) {
          if (write()) {
            System.arraycopy(work, 0, published, 0, work.length);
            pubMinX = passMinX;
            pubMinZ = passMinZ;
            pubBaseY = passBaseY;
          }
        }
      }
    } catch (Throwable t) {
      row = -1;
      nextPass = System.nanoTime() + 2_000_000_000L;
      if (!errorLogged) {
        errorLogged = true;
        LOG.error("[GarryCraft] Could not read the far terrain", t);
      }
    }
  }

  private static void scanRows(Level level, int until) {
    var pos = new BlockPos.MutableBlockPos();
    int minY = level.getMinY();
    boolean near = passNearX != Integer.MIN_VALUE;
    for (; row < until; row++) {
      int z = passMinZ + row;
      int i = row * SIZE * 3;
      for (int dx = 0; dx < SIZE; dx++, i += 3) {
        int x = passMinX + dx;
        if (near && x >= passNearX && x < passNearX1 && z >= passNearZ && z < passNearZ1) {
          unknown(i); // detailed zone: already sent block by block
          continue;
        }
        int h = level.getHeight(Heightmap.Types.MOTION_BLOCKING, x, z); // top + 1
        if (h <= minY) {
          unknown(i); // chunk not loaded, or empty
          continue;
        }
        pos.set(x, h - 1, z);
        var fluid = level.getBlockState(pos).getFluidState();
        byte kind = (byte) '1';
        if (!fluid.isEmpty()) {
          String n = fluid.getType().getClass().getName();
          kind = n.contains("Lava") ? (byte) '3' : (byte) '2';
        }
        int rel = h - passBaseY;
        if (rel < 0) rel = 0;
        if (rel > 254) {
          unknown(i); // far above the player (Nether ceiling...)
          continue;
        }
        work[i] = HEX[rel >> 4];
        work[i + 1] = HEX[rel & 15];
        work[i + 2] = kind;
      }
    }
  }

  private static void unknown(int i) {
    work[i] = 'F';
    work[i + 1] = 'F';
    work[i + 2] = '0';
  }

  private static boolean write() {
    String header = String.format(Locale.ROOT, "GH1 %d %d %d %d %d %d %d %d\n",
        ++seq, TerrainLink.ox, TerrainLink.oy, TerrainLink.oz, passMinX, passMinZ, SIZE, passBaseY);
    byte[] head = header.getBytes(StandardCharsets.US_ASCII);
    byte[] all = new byte[head.length + work.length + 1];
    System.arraycopy(head, 0, all, 0, head.length);
    System.arraycopy(work, 0, all, head.length, work.length);
    all[all.length - 1] = '\n';
    if (!ShmLink.needFile(ShmLink.TERRAIN_FAR, ShmLink.write(ShmLink.TERRAIN_FAR, all))) return true;
    Path tmp = folder.resolve("terrain_far.tmp");
    Path target = folder.resolve("terrain_far.txt");
    try {
      Files.write(tmp, all);
      try {
        Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
      } catch (AtomicMoveNotSupportedException e) {
        Files.move(tmp, target, StandardCopyOption.REPLACE_EXISTING);
      }
      return true;
    } catch (IOException e) {
      return false;
    }
  }
}
