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
 * Copie chaque image de Minecraft dans la mémoire partagée « Local\GarryCraftFrame », lue par le
 * compositeur GarryCraft dans Garry's Mod (add-on ReShade), qui la place derrière la scène de GMod.
 *
 * <p>Deux plans, comme dans EldenCraft (FrameExporter, licence MIT) : le monde seul, copié juste
 * avant la main ; puis l'image est effacée en transparent, Minecraft y dessine la main et le HUD, et
 * ce plan est copié à la fin de l'image. Les copies sont asynchrones (lecture GPU) et publiées quand
 * la carte graphique a terminé.
 *
 * <pre>
 * « Local\GarryCraftFrame3 », en-tête (4096 octets, petit-boutiste)
 *   0 int magie "GCFR"   4 int version (3)
 *   40 long battement : incrémenté par le compositeur à chaque image de GMod
 *   64 + 64 × i : emplacement i (0 ou 1) :
 *     +0 long séquence (impaire pendant l'écriture)  +8 long numéro de pose de caméra
 *     +16 long numéro d'image  +24 int largeur  +28 int hauteur
 *     +32 int drapeaux : 1 = plan HUD présent, 2 = menu Q ouvert (ne pas poser le HUD),
 *         4 = plan profondeur présent
 *     +36 float plan proche, +40 float plan lointain de la projection de Minecraft (blocs)
 * 4096 + i × 3 × PLAN : monde de l'emplacement i (RGBA8, lignes de bas en haut), son HUD
 *   (RGBA8 prémultiplié) à + PLAN, sa profondeur (float 32 bits, 0..1) à + 2 × PLAN.
 * </pre>
 *
 * <p>Synchronisation : la copie est asynchrone, l'image arrive donc une ou deux images après sa
 * pose de caméra. À chaque publication, la pose exacte de l'image est écrite dans
 * pose_frame.txt ; GMod dessine avec cette pose et écrit son numéro dans render_seq.txt ; le
 * compositeur prend l'emplacement qui porte ce numéro. Les objets de GMod restent ainsi collés
 * au monde Minecraft, même en tournant vite.
 *
 * Sans compositeur vivant (GMod fermé ou sans ReShade), rien n'est fait : Minecraft s'affiche
 * normalement.
 */
public final class FrameLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  private static final int MAGIC = 0x52464347; // "GCFR"
  private static final int VERSION = 3;
  private static final long SLOT_HEADER = 64, SLOT_STRIDE = 64;
  private static final long HEADER = 4096;
  private static final int MAX_W = 1920, MAX_H = 1080;
  private static final long PLANE_MAX = (long) MAX_W * MAX_H * 4;
  private static final long PLANE_COUNT = 3; // monde, HUD, profondeur (float 32 bits)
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
      world = RenderSystem.getDevice().createBuffer(() -> "garrycraft monde", usage, n);
      overlay = RenderSystem.getDevice().createBuffer(() -> "garrycraft hud", usage, n);
      depth = RenderSystem.getDevice().createBuffer(() -> "garrycraft profondeur", usage, n);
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

  /** Le compositeur de GMod a-t-il donné signe de vie dans la dernière seconde ? */
  static boolean compositorAlive() {
    if (!ensureShm()) return false;
    long beat = shm.get(LONG, 40);
    long now = System.nanoTime();
    if (lastBeat < 0) {
      lastBeat = beat; // valeur laissée par une session précédente : on attend qu'elle bouge
      return false;
    }
    if (beat != lastBeat) {
      lastBeat = beat;
      beatChangedAt = now;
    }
    boolean alive = beatChangedAt != 0 && now - beatChangedAt < 1_000_000_000L;
    if (alive != loggedAlive) {
      loggedAlive = alive;
      LOG.info("[GarryCraft] Compositeur GMod {}", alive ? "détecté : l'image de Minecraft passe dans GMod" : "absent : affichage normal");
    }
    return alive;
  }

  /** Juste avant la main : copie du monde, puis l'image est vidée pour la main et le HUD. */
  private static int screenW, screenH;

  /**
   * Taille de l'image de Minecraft, écrite dans screen.txt quand elle change : GMod règle son format
   * d'image (et donc sa perspective) dessus, même si sa propre résolution est différente.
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
      // réessayé à l'image suivante
    }
  }

  public static void captureWorld(RenderTarget target) {
    current = null;
    publishScreenSize(target.width, target.height);
    // Seulement quand la fenêtre de GMod couvre Minecraft : sinon, Minecraft doit s'afficher
    // normalement (l'image est vidée après la copie du monde).
    if (!compositorAlive() || !Overlay.covering()) return;
    int w = target.width, h = target.height;
    if (w <= 0 || h <= 0 || w > MAX_W || h > MAX_H) {
      if (!warnedSize) {
        warnedSize = true;
        LOG.warn("[GarryCraft] Image {}x{} trop grande (max {}x{}) : pas de compositing", w, h, MAX_W, MAX_H);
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
    if (c == null) return; // les trois copies précédentes ne sont pas encore terminées
    try {
      if (c.world == null || c.width != w || c.height != h) c.allocate(w, h);
      c.busy = true;
      c.frame = ++frameCounter;
      c.poseSeq = PoseLink.currentSeq();
      c.menu = Menu.open;
      var encoder = RenderSystem.getDevice().createCommandEncoder();
      encoder.copyTextureToBuffer(target.getColorTexture(), c.world, 0L, () -> {}, 0);
      // Profondeur du monde (avant la main) : le compositeur la met dans GMod, qui cache alors
      // ses objets exactement derrière tout ce que Minecraft dessine.
      c.hasDepth = false;
      var depthTexture = target.getDepthTexture();
      float far = depthFar();
      if (depthTexture != null && far > 0 && !depthFailed) restoreReadBuffer(); // cherche le FBO avant
      if (depthTexture != null && far > 0 && !depthFailed) {
        try {
          encoder.copyTextureToBuffer(depthTexture, c.depth, 0L, () -> {}, 0);
          restoreReadBuffer();
          c.hasDepth = true;
          c.zNear = 0.05f; // Camera.setupPerspective(0.05F, depthFar, ...)
          c.zFar = far;
        } catch (RuntimeException e) {
          depthFailed = true;
          LOG.warn("[GarryCraft] Profondeur de Minecraft non copiable : masquage approximatif", e);
        }
      }
      encoder.clearColorTexture(target.getColorTexture(), TRANSPARENT);
      current = c;
    } catch (RuntimeException e) {
      c.busy = false;
      fail("Copie du monde impossible", e);
    }
  }

  /** Fin de l'image : la main et le HUD sont dessinés sur fond transparent ; on les copie. */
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
      fail("Copie du HUD impossible", e);
    }
  }

  private static void publish(Capture c) {
    try {
      if (shm == null) return;
      // On écrase l'emplacement le plus ancien ; l'autre garde l'image précédente, au cas où GMod
      // dessinerait encore avec sa pose.
      long f0 = shm.get(LONG, SLOT_HEADER + 16), f1 = shm.get(LONG, SLOT_HEADER + SLOT_STRIDE + 16);
      int slot = f0 <= f1 ? 0 : 1;
      long h = SLOT_HEADER + slot * SLOT_STRIDE;
      long data = HEADER + slot * PLANE_COUNT * PLANE_MAX;
      long seq = shm.get(LONG, h);
      if ((seq & 1L) != 0) seq++;
      shm.set(LONG, h, seq + 1); // écriture en cours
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
      shm.set(LONG, h, seq + 2); // image complète
      PoseLink.publishFramePose(c.poseSeq);
    } catch (RuntimeException e) {
      fail("Publication de l'image impossible", e);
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
  private static int readFbo = -2; // -2 : pas encore cherché, -1 : pas OpenGL

  /**
   * OpenGL : copier une profondeur met le « read buffer » du FBO de copie de Minecraft à
   * GL_NONE, et Minecraft ne le remet jamais (ses copies de couleur suivantes ne lisaient plus
   * rien : le monde disparaissait, il ne restait que le ciel). On le remet sur la couleur.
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
        // OpenGL sans accès au FBO de copie : on ne copie pas la profondeur (sinon plus d'image).
        String backendName = "";
        try {
          backendName = RenderSystem.getDevice().getDeviceInfo().backendName();
        } catch (Throwable ignored) {
          // inconnu
        }
        if (backendName.toLowerCase(java.util.Locale.ROOT).contains("gl")) {
          depthFailed = true;
          LOG.warn("[GarryCraft] Profondeur désactivée : FBO de copie OpenGL introuvable ({})", backendName);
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
        // classe parente
      }
    }
    return null;
  }
  private static java.lang.reflect.Field depthFarField;

  /** Distance du plan lointain de la caméra de Minecraft (Camera.depthFar, champ privé). */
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
      if (handle.address() == 0) throw new IllegalStateException("CreateFileMappingW a échoué");
      MemorySegment view = (MemorySegment) map.invoke(handle, 0xF001F, 0, 0, SIZE);
      if (view.address() == 0) throw new IllegalStateException("MapViewOfFile a échoué");
      shm = view.reinterpret(SIZE); // gardée ouverte jusqu'à la fermeture de Minecraft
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
      fail("Mémoire partagée indisponible", t);
      return false;
    }
  }
}
