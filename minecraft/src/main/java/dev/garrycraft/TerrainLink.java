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
 * Étape 3 : envoie à Garry's Mod les blocs solides autour du joueur, pour que les objets GMod
 * tombent sur le vrai terrain Minecraft et soient cachés derrière ses murs.
 *
 * <p>Fichier garrysmod/data/garrycraft/terrain.txt, réécrit seulement quand la zone ou ses blocs
 * changent (au plus 4 fois par seconde) :
 *
 * <pre>
 * GT1 seq ox oy oz minX minY minZ sizeX sizeY sizeZ
 * 0110... (sizeX * sizeY * sizeZ caractères, '1' = bloc plein, '5' solide partiel ou transparent,
 *         '2' eau, '3' lave, '4' feu,
 *         '0' le reste ; x puis z puis y le plus lent)
 * </pre>
 *
 * (ox, oy, oz) est l'origine de la session : le bloc où se trouvait la caméra au départ. GMod place
 * ce bloc en un point fixe de sa map ; tout le reste en découle.
 */
public final class TerrainLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  static final int RADIUS = 32; // blocs autour du joueur, à l'horizontale (au-delà : FarTerrainLink)
  static final int BELOW = 24, ABOVE = 24; // blocs sous et au-dessus de la caméra
  private static final int LAYERS_PER_FRAME = 6; // couches lues par image (pas d'à-coup)
  static final int SX = RADIUS * 2 + 1, SY = BELOW + ABOVE + 1, SZ = RADIUS * 2 + 1;

  private static final int RECENTER = 4;
  // En hauteur, la zone ne bouge qu'après 10 blocs : un recentrage vertical refait tout le
  // terrain de GMod (et dérangeait les objets posés dessus, comme les véhicules).
  private static final int RECENTER_Y = 10;
  private static int centerX, centerY, centerZ;
  private static Path folder;
  private static Level lastLevel;
  private static boolean hasOrigin;
  static int ox, oy, oz;
  private static long seq, nextScan;
  private static int lastMinX = Integer.MIN_VALUE, lastMinY, lastMinZ;
  /** Zone détaillée actuellement envoyée à GMod (Integer.MIN_VALUE : aucune). */
  static volatile int nearMinX = Integer.MIN_VALUE, nearMinZ;
  private static final byte[] cells = new byte[SX * SY * SZ];
  private static final byte[] previous = new byte[SX * SY * SZ];
  private static boolean pendingWrite, errorLogged;
  private static int scanLayer = -1; // couche en cours de lecture, -1 : pas de passage en cours
  private static int passMinX, passMinY, passMinZ;
  // Formes des blocs partiels (barrières, dalles, escaliers, portes...) : « index x0 y0 z0 x1 y1 z1 »
  // en seizièmes de bloc, plusieurs boîtes séparées par « ; ». GMod s'en sert pour cacher ses
  // objets derrière la vraie forme du bloc, pas derrière un cube entier.
  private static StringBuilder shapes = new StringBuilder(), previousShapes = new StringBuilder();

  private TerrainLink() {}

  static void init(Path gmodFolder) {
    folder = gmodFolder;
  }

  static boolean hasOrigin() {
    return hasOrigin;
  }

  /** Sur le thread de rendu, à chaque image, avec la position de la caméra. */
  static void tick(double camX, double camY, double camZ) {
    if (folder == null) return;
    Minecraft mc = Minecraft.getInstance();
    Level level = mc.level;
    if (level == null) return;
    int cx = (int) Math.floor(camX), cy = (int) Math.floor(camY), cz = (int) Math.floor(camZ);
    if (level != lastLevel) {
      // Nouveau monde (ou dimension) : nouvelle origine, et GMod repart de zéro.
      lastLevel = level;
      ox = cx; oy = cy; oz = cz;
      hasOrigin = true;
      lastMinX = Integer.MIN_VALUE;
      nearMinX = Integer.MIN_VALUE;
      scanLayer = -1;
      FarTerrainLink.reset();
      LOG.info("[GarryCraft] Origine du terrain : bloc ({}, {}, {})", ox, oy, oz);
    }
    try {
      if (scanLayer < 0) {
        long now = System.nanoTime();
        if (now < nextScan) return;
        nextScan = now + 250_000_000L;
        // La zone reste en place tant que la caméra ne s'éloigne pas de plus de 4 blocs de son
        // centre : GMod ne reconstruit pas son terrain à chaque pas.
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
      // Quelques couches par image : la zone (65 x 49 x 65 blocs) est lue en quelques images.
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
        LOG.error("[GarryCraft] Lecture du terrain impossible", t);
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
          // Les barrières posées pour les objets GMod ne font pas partie du terrain.
          boolean solid = !BarrierLink.isOurs(pos.asLong()) && !state.isAir()
              && !state.getCollisionShape(level, pos, CollisionContext.empty()).isEmpty();
          // '1' : cube plein et opaque (collision ET masquage des objets GMod) ; '5' : solide mais
          // partiel ou transparent (barrière, dalle, escalier, porte, vitre, feuilles...) :
          // collision seulement, il ne cache rien derrière lui.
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

  /** Bloc partiel qui cache ce qui est derrière lui (pas une vitre, de la glace ou des barreaux). */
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
   * Case non solide : '2' eau, '3' lave, '4' feu, '0' air ou autre. Lu d'après les noms des
   * classes (WaterFluid, LavaFluid, FireBlock...), qui ne changent pas d'une version à l'autre.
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

  /** Écrit dans un fichier temporaire puis le renomme : GMod ne lit jamais un fichier à moitié écrit. */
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
      return false; // GMod lit peut-être le fichier : on réessaie au prochain passage
    }
  }
}
