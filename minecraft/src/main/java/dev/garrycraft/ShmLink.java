package dev.garrycraft;

import java.lang.foreign.Arena;
import java.lang.foreign.FunctionDescriptor;
import java.lang.foreign.Linker;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.SymbolLookup;
import java.lang.foreign.ValueLayout;
import java.lang.invoke.MethodHandle;
import java.lang.invoke.VarHandle;
import java.nio.charset.StandardCharsets;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Direct shared memory channel with Garry's Mod ("Local\GarryCraftLink1"), replacing the
 * text files in garrysmod/data/garrycraft. On the GMod side, the binary module
 * gmcl/gmsv_garrycraft_win64.dll (gmodmodule/src/gm_garrycraft.cpp) reads and writes the same
 * memory, with the same layout.
 *
 * <pre>
 * Header (4096 bytes, little-endian)
 *   0 int magic "GCLK"  4 int version (1)
 *   8 long GMod heartbeat (GetTickCount64, ms)   16 long Minecraft heartbeat
 * Slot i (0..15) at 4096 + i x 1 MiB:
 *   +0 long sequence (odd while being written)  +8 int length   +64 data (1 MiB - 64)
 * </pre>
 *
 * Each slot carries the full content of one of the former files. The files remain the
 * fallback: if GMod does not have the module (or is not running), everything works as before.
 */
public final class ShmLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");

  // Slots: same order as GC.LINK_SLOTS in garrycraft_shared.lua.
  static final int POSE = 0, POSE_FRAME = 1, RENDER_SEQ = 2, SCREEN = 3, TERRAIN = 4, LIGHT = 5,
      EVENTS = 6, MC_EVENTS = 7, MOBS = 8, PROPS = 9, VEHICLE = 10, NPCS = 11, REDSTONE = 12,
      WORLD = 13, GMOD_IN_GAME = 14, TERRAIN_FAR = 15;

  private static final int MAGIC = 0x4B4C4347; // "GCLK"
  private static final int VERSION = 1;
  private static final long HEADER = 4096, STRIDE = 1L << 20, SLOT_DATA = 64;
  private static final long CAPACITY = STRIDE - SLOT_DATA;
  private static final int SLOTS = 16;
  private static final long SIZE = HEADER + SLOTS * STRIDE;
  private static final ValueLayout.OfInt INT = ValueLayout.JAVA_INT_UNALIGNED;
  private static final ValueLayout.OfLong LONG = ValueLayout.JAVA_LONG_UNALIGNED;

  private static MemorySegment shm;
  private static MethodHandle tick;
  private static boolean failed, loggedAlive;
  private static final long[] lastFile = new long[SLOTS];

  private ShmLink() {}

  private static synchronized boolean ensure() {
    if (shm != null) return true;
    if (failed) return false;
    try {
      Linker linker = Linker.nativeLinker();
      SymbolLookup kernel = SymbolLookup.libraryLookup("kernel32", Arena.global());
      MethodHandle create = linker.downcallHandle(kernel.find("CreateFileMappingW").orElseThrow(),
          FunctionDescriptor.of(ValueLayout.ADDRESS, ValueLayout.ADDRESS, ValueLayout.ADDRESS,
              ValueLayout.JAVA_INT, ValueLayout.JAVA_INT, ValueLayout.JAVA_INT, ValueLayout.ADDRESS));
      MethodHandle map = linker.downcallHandle(kernel.find("MapViewOfFile").orElseThrow(),
          FunctionDescriptor.of(ValueLayout.ADDRESS, ValueLayout.ADDRESS, ValueLayout.JAVA_INT,
              ValueLayout.JAVA_INT, ValueLayout.JAVA_INT, ValueLayout.JAVA_LONG));
      tick = linker.downcallHandle(kernel.find("GetTickCount64").orElseThrow(),
          FunctionDescriptor.of(ValueLayout.JAVA_LONG));
      MemorySegment handle;
      try (Arena a = Arena.ofConfined()) {
        MemorySegment name = a.allocateFrom(ValueLayout.JAVA_BYTE,
            "Local\\GarryCraftLink1\0".getBytes(StandardCharsets.UTF_16LE));
        handle = (MemorySegment) create.invoke(MemorySegment.ofAddress(-1L), MemorySegment.NULL,
            4 /* PAGE_READWRITE */, (int) (SIZE >>> 32), (int) SIZE, name);
      }
      if (handle.address() == 0) throw new IllegalStateException("CreateFileMappingW failed");
      MemorySegment view = (MemorySegment) map.invoke(handle, 0xF001F, 0, 0, SIZE);
      if (view.address() == 0) throw new IllegalStateException("MapViewOfFile failed");
      MemorySegment s = view.reinterpret(SIZE);
      if (s.get(INT, 0) != MAGIC || s.get(INT, 4) != VERSION) {
        s.set(INT, 4, VERSION);
        VarHandle.releaseFence();
        s.set(INT, 0, MAGIC);
      }
      shm = s;
      return true;
    } catch (Throwable t) {
      failed = true;
      LOG.warn("[GarryCraft] Memory channel with GMod unavailable, using the files", t);
      return false;
    }
  }

  private static long now() {
    try {
      return (long) tick.invokeExact();
    } catch (Throwable t) {
      return 0;
    }
  }

  /** Minecraft heartbeat (every frame). */
  static void beat() {
    if (!ensure()) return;
    VarHandle.releaseFence();
    shm.set(LONG, 16, now());
    gmodAlive(); // for the log
  }

  /** Did the GMod module beat within the last 1.5 seconds? */
  static boolean gmodAlive() {
    if (!ensure()) return false;
    long b = shm.get(LONG, 8);
    long n = now();
    boolean alive = b != 0 && n >= b && n - b < 1500;
    if (alive != loggedAlive) {
      loggedAlive = alive;
      LOG.info("[GarryCraft] Memory channel with GMod {}", alive ? "active" : "inactive: text files");
    }
    return alive;
  }

  private static long base(int slot) {
    return HEADER + slot * STRIDE;
  }

  /** Replaces the content of the slot. False if impossible (too big, no memory). */
  static synchronized boolean write(int slot, byte[] data) {
    return store(slot, data, false);
  }

  static boolean write(int slot, String text) {
    return write(slot, text.getBytes(StandardCharsets.US_ASCII));
  }

  /** Appends at the end (event queue). False if the slot is full or was never written. */
  static synchronized boolean append(int slot, String text) {
    return store(slot, text.getBytes(StandardCharsets.US_ASCII), true);
  }

  private static boolean store(int slot, byte[] data, boolean append) {
    if (!ensure()) return false;
    long b = base(slot);
    long s0 = shm.get(LONG, b);
    if ((s0 & 1) != 0) s0++; // previous writer interrupted
    long start = append ? shm.get(INT, b + 8) & 0xFFFFFFFFL : 0;
    if (append && (s0 == 0 || start > CAPACITY)) return false;
    if (start + data.length > CAPACITY) return false;
    shm.set(LONG, b, s0 + 1);
    VarHandle.fullFence();
    MemorySegment.copy(data, 0, shm, ValueLayout.JAVA_BYTE, b + SLOT_DATA + start, data.length);
    shm.set(INT, b + 8, (int) (start + data.length));
    VarHandle.releaseFence();
    shm.set(LONG, b, s0 + 2);
    return true;
  }

  /** Content of the slot, or null (never written, empty, or being written for too long). */
  static byte[] read(int slot) {
    if (!ensure()) return null;
    long b = base(slot);
    for (int tries = 0; tries < 64; tries++) {
      long s1 = shm.get(LONG, b);
      VarHandle.acquireFence();
      if (s1 == 0) return null;
      if ((s1 & 1) != 0) {
        Thread.onSpinWait();
        continue;
      }
      long len = shm.get(INT, b + 8) & 0xFFFFFFFFL;
      if (len == 0 || len > CAPACITY) return null;
      byte[] out = new byte[(int) len];
      MemorySegment.copy(shm, ValueLayout.JAVA_BYTE, b + SLOT_DATA, out, 0, out.length);
      VarHandle.acquireFence();
      if (shm.get(LONG, b) == s1) return out;
    }
    return null;
  }

  /** Reads the slot if GMod is connected to the memory, otherwise null (read the file). */
  static byte[] readFromGmod(int slot) {
    return gmodAlive() ? read(slot) : null;
  }

  /** Lines written by GMod: shared memory if GMod is connected to it, otherwise the file. */
  static java.util.List<String> readLines(int slot, java.nio.file.Path file) throws java.io.IOException {
    byte[] b = readFromGmod(slot);
    if (b != null) {
      return java.util.Arrays.asList(new String(b, StandardCharsets.US_ASCII).replace("\r", "").split("\n"));
    }
    return java.nio.file.Files.readAllLines(file, StandardCharsets.US_ASCII);
  }

  /**
   * After writing a large snapshot to memory: should the file be written too? Yes if
   * the memory could not be written or if GMod does not read it; otherwise only every 2 s
   * (the file stays roughly up to date in case we go back to the files).
   */
  static boolean needFile(int slot, boolean shmOk) {
    if (!shmOk || !gmodAlive()) return true;
    long n = System.currentTimeMillis();
    if (n - lastFile[slot] < 2000) return false;
    lastFile[slot] = n;
    return true;
  }
}
