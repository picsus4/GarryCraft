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
 * Canal direct en mémoire partagée avec Garry's Mod (« Local\GarryCraftLink1 »), à la place des
 * fichiers texte de garrysmod/data/garrycraft. Côté GMod, c'est le module binaire
 * gmcl/gmsv_garrycraft_win64.dll (gmodmodule/src/gm_garrycraft.cpp) qui lit et écrit la même
 * mémoire, avec la même disposition.
 *
 * <pre>
 * En-tête (4096 octets, petit-boutiste)
 *   0 int magie "GCLK"  4 int version (1)
 *   8 long battement de GMod (GetTickCount64, ms)   16 long battement de Minecraft
 * Emplacement i (0..15) à 4096 + i × 1 Mio :
 *   +0 long séquence (impaire pendant l'écriture)  +8 int longueur   +64 données (1 Mio - 64)
 * </pre>
 *
 * Chaque emplacement porte le contenu complet d'un des anciens fichiers. Les fichiers restent la
 * solution de secours : si GMod n'a pas le module (ou n'est pas lancé), tout continue comme avant.
 */
public final class ShmLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");

  // Emplacements : même ordre que GC.LINK_SLOTS dans garrycraft_shared.lua.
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
      if (handle.address() == 0) throw new IllegalStateException("CreateFileMappingW a échoué");
      MemorySegment view = (MemorySegment) map.invoke(handle, 0xF001F, 0, 0, SIZE);
      if (view.address() == 0) throw new IllegalStateException("MapViewOfFile a échoué");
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
      LOG.warn("[GarryCraft] Canal mémoire avec GMod indisponible, les fichiers sont utilisés", t);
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

  /** Battement de Minecraft (à chaque image). */
  static void beat() {
    if (!ensure()) return;
    VarHandle.releaseFence();
    shm.set(LONG, 16, now());
    gmodAlive(); // pour le journal
  }

  /** Le module GMod a-t-il battu dans les 1,5 dernières secondes ? */
  static boolean gmodAlive() {
    if (!ensure()) return false;
    long b = shm.get(LONG, 8);
    long n = now();
    boolean alive = b != 0 && n >= b && n - b < 1500;
    if (alive != loggedAlive) {
      loggedAlive = alive;
      LOG.info("[GarryCraft] Canal mémoire avec GMod {}", alive ? "actif" : "inactif : fichiers texte");
    }
    return alive;
  }

  private static long base(int slot) {
    return HEADER + slot * STRIDE;
  }

  /** Remplace le contenu de l'emplacement. Faux si impossible (trop gros, pas de mémoire). */
  static synchronized boolean write(int slot, byte[] data) {
    return store(slot, data, false);
  }

  static boolean write(int slot, String text) {
    return write(slot, text.getBytes(StandardCharsets.US_ASCII));
  }

  /** Ajoute à la fin (file d'événements). Faux si l'emplacement est plein ou jamais écrit. */
  static synchronized boolean append(int slot, String text) {
    return store(slot, text.getBytes(StandardCharsets.US_ASCII), true);
  }

  private static boolean store(int slot, byte[] data, boolean append) {
    if (!ensure()) return false;
    long b = base(slot);
    long s0 = shm.get(LONG, b);
    if ((s0 & 1) != 0) s0++; // écrivain précédent interrompu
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

  /** Contenu de l'emplacement, ou null (jamais écrit, vide, ou en cours d'écriture trop longtemps). */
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

  /** Lit l'emplacement si GMod est branché sur la mémoire, sinon null (lire le fichier). */
  static byte[] readFromGmod(int slot) {
    return gmodAlive() ? read(slot) : null;
  }

  /** Lignes écrites par GMod : mémoire partagée si GMod y est branché, sinon le fichier. */
  static java.util.List<String> readLines(int slot, java.nio.file.Path file) throws java.io.IOException {
    byte[] b = readFromGmod(slot);
    if (b != null) {
      return java.util.Arrays.asList(new String(b, StandardCharsets.US_ASCII).replace("\r", "").split("\n"));
    }
    return java.nio.file.Files.readAllLines(file, StandardCharsets.US_ASCII);
  }

  /**
   * Après l'écriture d'un gros instantané en mémoire : faut-il aussi écrire le fichier ? Oui si
   * la mémoire n'a pas pu être écrite ou si GMod ne la lit pas ; sinon seulement toutes les 2 s
   * (le fichier reste à peu près à jour si on revient aux fichiers).
   */
  static boolean needFile(int slot, boolean shmOk) {
    if (!shmOk || !gmodAlive()) return true;
    long n = System.currentTimeMillis();
    if (n - lastFile[slot] < 2000) return false;
    lastFile[slot] = n;
    return true;
  }
}
