package dev.garrycraft;

import com.mojang.blaze3d.pipeline.RenderTarget;
import net.minecraft.client.Minecraft;
import com.mojang.blaze3d.systems.RenderSystem;
import com.mojang.renderpearl.api.buffers.GpuBuffer;
import java.lang.foreign.Arena;
import java.lang.foreign.FunctionDescriptor;
import java.lang.foreign.Linker;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.SymbolLookup;
import java.lang.foreign.ValueLayout;
import java.lang.invoke.MethodHandle;
import java.lang.invoke.VarHandle;
import java.nio.charset.StandardCharsets;
import org.joml.Vector4f;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Copies every Minecraft frame into the "Local\GarryCraftFrame" shared memory, read by the
 * GarryCraft compositor in Garry's Mod (ReShade add-on), which puts it behind the GMod scene.
 *
 * <p>Two planes, as in EldenCraft (FrameExporter, MIT license): the world alone, copied right
 * before the hand; then the image is cleared to transparent, Minecraft draws the hand and the HUD on it, and
 * that plane is copied at the end of the frame. The copies are asynchronous (GPU readback) and published when
 * the GPU is done.
 *
 * <pre>
 * "Local\GarryCraftFrame3", header (4096 bytes, little-endian)
 *   0 int magic "GCFR"   4 int version (3)
 *   40 long heartbeat: incremented by the compositor on every GMod frame
 *   64 + 64 x i: slot i (0 or 1):
 *     +0 long sequence (odd while being written)  +8 long camera pose number
 *     +16 long frame number  +24 int width  +28 int height
 *     +32 int flags: 1 = HUD plane present, 2 = Q menu open (do not draw the HUD),
 *         4 = depth plane present
 *     +36 float near plane, +40 float far plane of the Minecraft projection (blocks)
 * 4096 + i x 3 x PLANE: world of slot i (RGBA8, rows bottom to top), its HUD
 *   (premultiplied RGBA8) at + PLANE, its depth (32-bit float, 0..1) at + 2 x PLANE.
 * </pre>
 *
 * <p>Synchronization: the copy is asynchronous, so the frame arrives one or two frames after its
 * camera pose. On every publication, the exact pose of the frame is written to
 * pose_frame.txt; GMod draws with that pose and writes its number to render_seq.txt; the
 * compositor takes the slot carrying that number. GMod objects thus stay glued
 * to the Minecraft world, even when turning fast.
 *
 * Without a live compositor (GMod closed or without ReShade), nothing is done: Minecraft is shown
 * normally.
 */
public final class FrameLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  private static final int MAGIC = 0x52464347; // "GCFR"
  private static final int VERSION = 3;
  private static final long SLOT_HEADER = 64, SLOT_STRIDE = 64;
  private static final long HEADER = 4096;
  private static final int MAX_W = 1920, MAX_H = 1080;
  private static final long PLANE_MAX = (long) MAX_W * MAX_H * 4;
  private static final long PLANE_COUNT = 3; // world, HUD, depth (32-bit float)
  private static final long SIZE = HEADER + 2 * PLANE_COUNT * PLANE_MAX;
  private static final int RING = 3;
  private static final Vector4f TRANSPARENT = new Vector4f(0, 0, 0, 0);
  private static final ValueLayout.OfInt INT = ValueLayout.JAVA_INT_UNALIGNED;
  private static final ValueLayout.OfLong LONG = ValueLayout.JAVA_LONG_UNALIGNED;

  private static MemorySegment shm;
  private static boolean failed, loggedAlive, warnedSize;
  private static long lastBeat = -1, beatChangedAt;
  private static final Capture[] ring = new Capture[RING];
  private static Capture current;
  private static long frameCounter;

  private static final class Capture {
    GpuBuffer world, overlay, depth;
    int width, height;
    boolean busy, menu, hasDepth;
    float zNear, zFar;
    long frame, poseSeq;

    void allocate(int w, int h) {
      free();
      long n = (long) w * h * 4;
      int usage = GpuBuffer.USAGE_MAP_READ | GpuBuffer.USAGE_COPY_DST;
      world = RenderSystem.getDevice().createBuffer(() -> "garrycraft world", usage, n);
      overlay = RenderSystem.getDevice().createBuffer(() -> "garrycraft hud", usage, n);
      depth = RenderSystem.getDevice().createBuffer(() -> "garrycraft depth", usage, n);
      width = w;
      height = h;
    }

    void free() {
      if (world != null) world.close();
      if (overlay != null) overlay.close();
      if (depth != null) depth.close();
      world = overlay = depth = null;
    }
  }

  private FrameLink() {}

  /** Did the GMod compositor show signs of life in the last second? */
  static boolean compositorAlive() {
    if (!ensureShm()) return false;
    long beat = shm.get(LONG, 40);
    long now = System.nanoTime();
    if (lastBeat < 0) {
      lastBeat = beat; // value left by a previous session: wait for it to move
      return false;
    }
    if (beat != lastBeat) {
      lastBeat = beat;
      beatChangedAt = now;
    }
    boolean alive = beatChangedAt != 0 && now - beatChangedAt < 1_000_000_000L;
    if (alive != loggedAlive) {
      loggedAlive = alive;
      LOG.info("[GarryCraft] GMod compositor {}", alive ? "detected: the Minecraft image goes into GMod" : "missing: normal display");
    }
    return alive;
  }

  /** Right before the hand: copy of the world, then the image is cleared for the hand and the HUD. */
  private static int screenW, screenH;

  /**
   * Size of the Minecraft image, written to screen.txt when it changes: GMod sets its image
   * aspect (and therefore its perspective) from it, even if its own resolution is different.
   */
  private static void publishScreenSize(int w, int h) {
    if (w == screenW && h == screenH) return;
    if (PoseLink.gmodFolder == null) return;
    ShmLink.write(ShmLink.SCREEN, w + " " + h + "\n");
    try {
      java.nio.file.Files.writeString(PoseLink.gmodFolder.resolve("screen.txt"), w + " " + h + "\n");
      screenW = w;
      screenH = h;
    } catch (java.io.IOException e) {
      // retried on the next frame
    }
  }

  public static void captureWorld(RenderTarget target) {
    current = null;
    publishScreenSize(target.width, target.height);
    // Only when the GMod window covers Minecraft: otherwise, Minecraft must be shown
    // normally (the image is cleared after the world copy).
    if (!compositorAlive() || !Overlay.covering()) return;
    int w = target.width, h = target.height;
    if (w <= 0 || h <= 0 || w > MAX_W || h > MAX_H) {
      if (!warnedSize) {
        warnedSize = true;
        LOG.warn("[GarryCraft] Image {}x{} too large (max {}x{}): no compositing", w, h, MAX_W, MAX_H);
      }
      return;
    }
    Capture c = null;
    for (int i = 0; i < RING; i++) {
      if (ring[i] == null) ring[i] = new Capture();
      if (!ring[i].busy) {
        c = ring[i];
        break;
      }
    }
    if (c == null) return; // the three previous copies are not finished yet
    try {
      if (c.world == null || c.width != w || c.height != h) c.allocate(w, h);
      c.busy = true;
      c.frame = ++frameCounter;
      c.poseSeq = PoseLink.currentSeq();
      c.menu = Menu.open;
      var encoder = RenderSystem.getDevice().createCommandEncoder();
      encoder.copyTextureToBuffer(target.getColorTexture(), c.world, 0L, () -> {}, 0);
      // World depth (before the hand): the compositor puts it into GMod, which then hides
      // its objects exactly behind everything Minecraft draws.
      c.hasDepth = false;
      var depthTexture = target.getDepthTexture();
      float far = depthFar();
      if (depthTexture != null && far > 0 && !depthFailed) restoreReadBuffer(); // finds the FBO first
      if (depthTexture != null && far > 0 && !depthFailed) {
        try {
          encoder.copyTextureToBuffer(depthTexture, c.depth, 0L, () -> {}, 0);
          restoreReadBuffer();
          c.hasDepth = true;
          c.zNear = 0.05f; // Camera.setupPerspective(0.05F, depthFar, ...)
          c.zFar = far;
        } catch (RuntimeException e) {
          depthFailed = true;
          LOG.warn("[GarryCraft] Minecraft depth not copyable: approximate masking", e);
        }
      }
      encoder.clearColorTexture(target.getColorTexture(), TRANSPARENT);
      current = c;
    } catch (RuntimeException e) {
      c.busy = false;
      fail("World copy failed", e);
    }
  }

  /** End of the frame: the hand and the HUD are drawn on a transparent background; we copy them. */
  public static void captureOverlay(RenderTarget target) {
    Capture c = current;
    current = null;
    if (c == null) return;
    if (target.width != c.width || target.height != c.height) {
      c.busy = false;
      return;
    }
    try {
      RenderSystem.getDevice()
          .createCommandEncoder()
          .copyTextureToBuffer(target.getColorTexture(), c.overlay, 0L, () -> publish(c), 0);
    } catch (RuntimeException e) {
      c.busy = false;
      fail("HUD copy failed", e);
    }
  }

  private static void publish(Capture c) {
    try {
      if (shm == null) return;
      // We overwrite the oldest slot; the other keeps the previous frame, in case GMod
      // is still drawing with its pose.
      long f0 = shm.get(LONG, SLOT_HEADER + 16), f1 = shm.get(LONG, SLOT_HEADER + SLOT_STRIDE + 16);
      int slot = f0 <= f1 ? 0 : 1;
      long h = SLOT_HEADER + slot * SLOT_STRIDE;
      long data = HEADER + slot * PLANE_COUNT * PLANE_MAX;
      long seq = shm.get(LONG, h);
      if ((seq & 1L) != 0) seq++;
      shm.set(LONG, h, seq + 1); // write in progress
      VarHandle.fullFence();
      long n = (long) c.width * c.height * 4;
      copy(c.world, data, n);
      copy(c.overlay, data + PLANE_MAX, n);
      if (c.hasDepth) copy(c.depth, data + 2 * PLANE_MAX, n);
      shm.set(ValueLayout.JAVA_FLOAT_UNALIGNED, h + 36, c.zNear);
      shm.set(ValueLayout.JAVA_FLOAT_UNALIGNED, h + 40, c.zFar);
      shm.set(LONG, h + 8, c.poseSeq);
      shm.set(LONG, h + 16, c.frame);
      shm.set(INT, h + 24, c.width);
      shm.set(INT, h + 28, c.height);
      shm.set(INT, h + 32, 1 | (c.menu ? 2 : 0) | (c.hasDepth ? 4 : 0));
      VarHandle.fullFence();
      shm.set(LONG, h, seq + 2); // frame complete
      PoseLink.publishFramePose(c.poseSeq);
    } catch (RuntimeException e) {
      fail("Frame publication failed", e);
    } finally {
      c.busy = false;
    }
  }

  private static void copy(GpuBuffer buffer, long offset, long n) {
    try (var view = buffer.map(true, false)) {
      MemorySegment.copy(MemorySegment.ofBuffer(view.data()), 0L, shm, offset, n);
    }
  }

  private static boolean depthFailed;
  private static int readFbo = -2; // -2: not looked up yet, -1: not OpenGL

  /**
   * OpenGL: copying a depth sets the "read buffer" of Minecraft's copy FBO to
   * GL_NONE, and Minecraft never resets it (its next color copies read
   * nothing: the world disappeared, only the sky was left). We set it back to the color.
   */
  private static void restoreReadBuffer() {
    if (readFbo == -2) {
      readFbo = -1;
      try {
        Object device = RenderSystem.getDevice();
        Object backend = field(device, "backend");
        Object encoder = backend == null ? null : field(backend, "encoder");
        if (encoder != null && encoder.getClass().getSimpleName().equals("GlCommandEncoder")) {
          Object id = field(encoder, "readFbo");
          if (id instanceof Integer n) readFbo = n;
        }
      } catch (Throwable t) {
        readFbo = -1;
      }
      if (readFbo < 0) {
        // OpenGL without access to the copy FBO: the depth is not copied (otherwise no more image).
        String backendName = "";
        try {
          backendName = RenderSystem.getDevice().getDeviceInfo().backendName();
        } catch (Throwable ignored) {
          // unknown
        }
        if (backendName.toLowerCase(java.util.Locale.ROOT).contains("gl")) {
          depthFailed = true;
          LOG.warn("[GarryCraft] Depth disabled: OpenGL copy FBO not found ({})", backendName);
        }
      }
    }
    if (readFbo < 0) return;
    com.mojang.renderpearl.backend.opengl.GlStateManager._glBindFramebuffer(36008, readFbo); // READ
    com.mojang.renderpearl.backend.opengl.GlStateManager._glReadBuffer(36064); // COLOR_ATTACHMENT0
    com.mojang.renderpearl.backend.opengl.GlStateManager._glBindFramebuffer(36008, 0);
  }

  private static Object device() {
    try {
      return RenderSystem.getDevice();
    } catch (Throwable t) {
      return null;
    }
  }

  private static Object field(Object target, String name) throws Exception {
    for (Class<?> c = target.getClass(); c != null; c = c.getSuperclass()) {
      try {
        var f = c.getDeclaredField(name);
        f.setAccessible(true);
        return f.get(target);
      } catch (NoSuchFieldException ignored) {
        // parent class
      }
    }
    return null;
  }
  private static java.lang.reflect.Field depthFarField;

  /** Distance of the far plane of the Minecraft camera (Camera.depthFar, private field). */
  private static float depthFar() {
    try {
      if (depthFarField == null) {
        depthFarField = net.minecraft.client.Camera.class.getDeclaredField("depthFar");
        depthFarField.setAccessible(true);
      }
      return depthFarField.getFloat(Minecraft.getInstance().gameRenderer.mainCamera());
    } catch (Throwable t) {
      return -1;
    }
  }

  private static void fail(String what, Throwable t) {
    if (!failed) LOG.error("[GarryCraft] {}", what, t);
    failed = true;
  }

  private static boolean ensureShm() {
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
      MemorySegment handle;
      try (Arena a = Arena.ofConfined()) {
        MemorySegment name = a.allocateFrom(ValueLayout.JAVA_BYTE,
            "Local\\GarryCraftFrame3\0".getBytes(StandardCharsets.UTF_16LE));
        handle = (MemorySegment) create.invoke(MemorySegment.ofAddress(-1L), MemorySegment.NULL,
            4 /* PAGE_READWRITE */, (int) (SIZE >>> 32), (int) SIZE, name);
      }
      if (handle.address() == 0) throw new IllegalStateException("CreateFileMappingW failed");
      MemorySegment view = (MemorySegment) map.invoke(handle, 0xF001F, 0, 0, SIZE);
      if (view.address() == 0) throw new IllegalStateException("MapViewOfFile failed");
      shm = view.reinterpret(SIZE); // kept open until Minecraft closes
      if (shm.get(INT, 0) != MAGIC || shm.get(INT, 4) != VERSION) {
        for (int i = 0; i < 2; i++) {
          shm.set(LONG, SLOT_HEADER + i * SLOT_STRIDE, 0L);
          shm.set(LONG, SLOT_HEADER + i * SLOT_STRIDE + 16, 0L);
        }
        shm.set(INT, 4, VERSION);
        shm.set(INT, 0, MAGIC);
      }
      return true;
    } catch (Throwable t) {
      fail("Shared memory unavailable", t);
      return false;
    }
  }
}
