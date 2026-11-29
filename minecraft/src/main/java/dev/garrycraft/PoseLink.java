package dev.garrycraft;

import java.io.IOException;
import java.io.RandomAccessFile;
import java.io.Reader;
import java.io.Writer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Arrays;
import java.util.Locale;
import java.util.Properties;
import net.fabricmc.loader.api.FabricLoader;
import net.minecraft.client.Camera;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Publie la pose de la caméra Minecraft dans garrysmod/data/garrycraft/pose.txt.
 *
 * <p>Format (une ligne ASCII, toujours 192 octets, complétée par des espaces) :
 *
 * <pre>GC9 seq x y z yaw pitch fov firstPerson spawnCount clearCount
 *     weapons attack secondaryCount reload wheel menu slotCount slot ox oy oz keys
 *     bodyX bodyY bodyZ bodyYaw speed crouch E</pre>
 *
 * <p>body* : position des pieds et orientation du corps du joueur, vitesse horizontale (blocs par
 * tick), accroupi : GMod y dessine son personnage en vue à la troisième personne (F5).
 *
 * <p>keys : touches de conduite et d'action pour GMod, à leur position physique (ZQSD en AZERTY) :
 * 1 avancer, 2 reculer, 4 gauche, 8 droite, 16 espace, 32 Maj, 64 « utiliser » de GMod (V, ou E
 * quand GMod vise quelque chose d'utilisable), 128 clic gauche en main Minecraft ; bits 8 à 13 :
 * outil en main (voir {@link Tools}) ; bits 14 à 19 : vie du joueur (demi-cœurs) ; bit 20 : clic droit
 * maintenu en mode armes.
 *
 * <p>Champs Physgun : voir {@link Physgun}.
 *
 * <p>(ox, oy, oz) = origine du terrain (voir {@link TerrainLink}).
 *
 * x, y, z en blocs (coordonnées Minecraft), yaw et pitch en degrés (convention Minecraft), fov =
 * champ de vision vertical en degrés. Le "E" final permet à GMod de rejeter une ligne lue pendant
 * son écriture. C'est un transport volontairement simple pour l'étape 1 ; il sera remplacé par un
 * canal plus rapide plus tard.
 */
public final class PoseLink {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  private static final int LINE_BYTES = 192;
  private static final String DEFAULT_GMOD_DATA =
      "C:\\Program Files (x86)\\Steam\\steamapps\\common\\GarrysMod\\garrysmod\\data";

  private static RandomAccessFile out, frameOut;
  private static final int HISTORY = 32;
  private static final long[] historySeq = new long[HISTORY];
  private static final byte[][] historyLine = new byte[HISTORY][LINE_BYTES];
  static Path gmodFolder; // garrysmod/data/garrycraft
  private static long seq;
  private static final byte[] line = new byte[LINE_BYTES];

  private PoseLink() {}

  public static void init() {
    Path data = Path.of(gmodDataFolder());
    if (!Files.isDirectory(data)) {
      LOG.warn(
          "[GarryCraft] Dossier data de Garry's Mod introuvable : {}. Corrige gmod_data dans"
              + " config/garrycraft.properties puis relance Minecraft.",
          data);
      return;
    }
    try {
      Path folder = data.resolve("garrycraft");
      Files.createDirectories(folder);
      TerrainLink.init(folder);
      FarTerrainLink.init(folder);
      Textures.export(folder);
      LightLink.init(folder);
      EventLink.init(folder);
      DriveLink.init(folder);
      MobLink.init(folder);
      BarrierLink.init(folder);
      ProxyLink.init(folder);
      WorldLink.init(folder);
      RedstoneLink.init(folder);
      gmodFolder = folder;
      Path file = folder.resolve("pose.txt");
      out = new RandomAccessFile(file.toFile(), "rw");
      out.setLength(0);
      frameOut = new RandomAccessFile(folder.resolve("pose_frame.txt").toFile(), "rw");
      frameOut.setLength(0);
      LOG.info("[GarryCraft] Pose de caméra publiée dans {}", file);
    } catch (IOException e) {
      LOG.error("[GarryCraft] Impossible d'ouvrir le fichier de pose", e);
      out = null;
    }
  }

  public static void publish(Camera camera) {
    if (out == null || !camera.isInitialized()) return;
    ShmLink.beat();
    pollKeys();
    var p = camera.position();
    TerrainLink.tick(p.x, p.y, p.z);
    FarTerrainLink.tick(p.x, p.y, p.z);
    LightLink.tick(p.x, p.y, p.z);
    EventLink.tick();
    MobLink.tick();
    BarrierLink.tick();
    ProxyLink.tick();
    WorldLink.tick();
    RedstoneLink.tick();
    if (!TerrainLink.hasOrigin()) return;
    readBody(camera);
    String text =
        String.format(
            Locale.ROOT,
            "GC9 %d %.4f %.4f %.4f %.3f %.3f %.3f %d %d %d %d %d %d %d %d %d %d %d %d %d %d %d %.4f %.4f %.4f %.2f %.4f %d E",
            ++seq,
            p.x,
            p.y,
            p.z,
            camera.yRot(),
            camera.xRot(),
            camera.getFov(),
            camera.isDetached() ? 0 : 1,
            spawnCount,
            clearCount,
            Physgun.mode ? 1 : 0,
            Physgun.attack ? 1 : 0,
            Physgun.secondaryCount,
            Physgun.reload ? 1 : 0,
            Physgun.wheel,
            Menu.open ? 1 : 0,
            Physgun.slotCount,
            Physgun.slot,
            TerrainLink.ox,
            TerrainLink.oy,
            TerrainLink.oz,
            keys,
            bodyX, bodyY, bodyZ, bodyYaw, bodySpeed, (bodyCrouch ? 1 : 0) | (bodyOnGround ? 2 : 0) | (bodyFlying ? 4 : 0));
    byte[] bytes = text.getBytes(StandardCharsets.US_ASCII);
    if (bytes.length > LINE_BYTES - 1) return; // coordonnées absurdes : on saute cette image
    Arrays.fill(line, (byte) ' ');
    System.arraycopy(bytes, 0, line, 0, bytes.length);
    line[LINE_BYTES - 1] = '\n';
    int k = (int) (seq % HISTORY);
    historySeq[k] = seq;
    System.arraycopy(line, 0, historyLine[k], 0, LINE_BYTES);
    ShmLink.write(ShmLink.POSE, line);
    try {
      out.seek(0);
      out.write(line);
    } catch (IOException e) {
      // GMod lit peut-être le fichier à cet instant : on réessaie à l'image suivante.
    }
  }

  /** Numéro de la dernière pose publiée (celle de l'image en cours de dessin). */
  static long currentSeq() {
    return seq;
  }

  /**
   * Une image de Minecraft vient d'être publiée pour le compositeur : on écrit la pose exacte avec
   * laquelle elle a été dessinée dans pose_frame.txt. GMod dessine avec celle-ci quand le
   * compositeur est actif : ses objets restent alignés sur le monde affiché.
   */
  static void publishFramePose(long poseSeq) {
    int k = (int) (poseSeq % HISTORY);
    if (frameOut == null || historySeq[k] != poseSeq) return;
    ShmLink.write(ShmLink.POSE_FRAME, historyLine[k]);
    try {
      frameOut.seek(0);
      frameOut.write(historyLine[k]);
    } catch (IOException e) {
      // GMod lit peut-être le fichier : la suivante passera
    }
  }

  private static double bodyX, bodyY, bodyZ, bodySpeed;
  private static float bodyYaw;
  private static boolean bodyCrouch, bodyOnGround, bodyFlying, hiddenByUs;

  /**
   * Corps du joueur pour GMod. En vue à la troisième personne avec GMod en jeu, Steve est rendu
   * invisible : c'est le personnage de GMod qui est dessiné à sa place.
   */
  private static void readBody(Camera camera) {
    var player = net.minecraft.client.Minecraft.getInstance().player;
    if (player == null) return;
    // Position et orientation interpolées entre deux ticks (comme le rendu de Minecraft et la
    // caméra) : sinon le corps avance par sauts 20 fois par seconde et semble glisser.
    float pt;
    try {
      pt = camera.getCameraEntityPartialTicks(net.minecraft.client.Minecraft.getInstance().getDeltaTracker());
    } catch (RuntimeException e) {
      pt = 1.0F;
    }
    var pos = player.getPosition(pt);
    bodyX = pos.x;
    bodyY = pos.y;
    bodyZ = pos.z;
    bodyYaw = net.minecraft.util.Mth.rotLerp(pt, player.yBodyRotO, bodyRotation(player));
    var v = player.getDeltaMovement();
    bodySpeed = Math.sqrt(v.x * v.x + v.z * v.z);
    bodyCrouch = player.isCrouching();
    bodyOnGround = player.onGround();
    bodyFlying = player.getAbilities().flying;
    boolean hide = camera.isDetached() && Overlay.isAttached();
    if (hide) {
      player.setInvisible(true);
      hiddenByUs = true;
    } else if (hiddenByUs) {
      player.setInvisible(false);
      hiddenByUs = false;
    }
  }

  /** LivingEntity.yBodyRot : orientation du corps (champ public dans Minecraft 26.3). */
  private static float bodyRotation(net.minecraft.world.entity.player.Player player) {
    return player.yBodyRot;
  }


  private static int spawnCount, clearCount, keys;

  // Positions physiques (codes de balayage) : W/Z, S, A/Q, D, espace, Maj gauche, V.
  private static final int[] KEY_SCANS = {0x11, 0x1F, 0x1E, 0x20, 0x39, 0x2A, 0x2F};

  private static int readKeys() throws Throwable {
    int bits = 0;
    for (int i = 0; i < KEY_SCANS.length; i++) {
      if (Win32.physicalKeyDown(KEY_SCANS[i])) bits |= 1 << i;
    }
    // E (position physique) : « utiliser » de GMod quand il vise quelque chose d'utilisable.
    if (DriveLink.wantsUse() && Win32.physicalKeyDown(0x12)) bits |= 64;
    // Clic gauche avec la main Minecraft (mode armes coupé) : coup de pioche, d'épée... sur les
    // objets et PNJ de GMod. Bits 8 à 13 : l'outil en main.
    if (!Physgun.mode && Win32.keyDown(0x01)) bits |= 128;
    // Mode armes : clic droit maintenu (viser, zoom des armes des addons).
    if (Physgun.mode && Win32.keyDown(0x02) && !Physgun.aimInteractive) bits |= 1 << 20;
    // Mode armes : F (position physique) = lampe torche de GMod.
    if (Physgun.mode && Win32.physicalKeyDown(0x21)) bits |= 1 << 21;
    // Mode armes : Ctrl gauche (sprint) et Alt gauche (marcher) pour les addons qui pilotent le
    // corps du joueur GMod (Metal Gear Solid V...).
    if (Physgun.mode && Win32.physicalKeyDown(0x1D)) bits |= 1 << 22;
    if (Physgun.mode && Win32.physicalKeyDown(0x38)) bits |= 1 << 23;
    bits |= Tools.heldCode() << 8;
    // Bits 14 à 19 : la vie du joueur (0 à 40, en demi-cœurs), affichée par le HUD de GMod.
    var player = net.minecraft.client.Minecraft.getInstance().player;
    if (player != null) bits |= Math.min(63, (int) Math.ceil(player.getHealth())) << 14;
    return bits;
  }
  private static boolean spawnHeld, clearHeld;
  private static String lastKeyState = "";
  private static boolean keyErrorLogged;

  /** G : faire apparaître un objet GMod devant soi. H : tout nettoyer. Hors menus et chat. */
  private static void pollKeys() {
    boolean g, h;
    try {
      long front = Win32.foregroundWindow();
      // En jeu : Minecraft est actif et retient la souris (ou cache le curseur). Dans un menu ou
      // le chat, le curseur est visible et libre : on ignore G et H.
      boolean focused = Win32.ownedByThisProcess(front);
      boolean captured = focused && Win32.mouseCapturedBy(front);
      boolean cursorHidden = !Win32.cursorVisible();
      boolean playing = focused && (captured || cursorHidden);
      String state = "actif=" + focused + " souris_retenue=" + captured
          + " curseur_cache=" + cursorHidden + " => touches " + (playing ? "acceptées" : "ignorées");
      if (!state.equals(lastKeyState)) {
        lastKeyState = state;
        LOG.info("[GarryCraft] État Minecraft : {}", state);
      }
      keys = playing ? readKeys() : 0;
      g = playing && Win32.keyDown(0x47); // touche G
      h = playing && Win32.keyDown(0x48); // touche H
      Physgun.poll(playing);
      Menu.poll(playing);
    } catch (Throwable t) {
      if (!keyErrorLogged) {
        keyErrorLogged = true;
        LOG.error("[GarryCraft] Lecture des touches impossible", t);
      }
      return;
    }
    if (g && !spawnHeld) {
      spawnCount++;
      LOG.info("[GarryCraft] Touche G : objet demandé à Garry's Mod (n°{})", spawnCount);
    }
    if (h && !clearHeld) {
      clearCount++;
      LOG.info("[GarryCraft] Touche H : nettoyage demandé à Garry's Mod");
    }
    spawnHeld = g;
    clearHeld = h;
  }

  /** Lit config/garrycraft.properties, en le créant avec le chemin Steam par défaut au besoin. */
  private static String gmodDataFolder() {
    Path config = FabricLoader.getInstance().getConfigDir().resolve("garrycraft.properties");
    Properties props = new Properties();
    try {
      if (Files.exists(config)) {
        try (Reader r = Files.newBufferedReader(config, StandardCharsets.UTF_8)) {
          props.load(r);
        }
      } else {
        props.setProperty("gmod_data", DEFAULT_GMOD_DATA);
        try (Writer w = Files.newBufferedWriter(config, StandardCharsets.UTF_8)) {
          props.store(w, "GarryCraft : chemin du dossier garrysmod\\data de Garry's Mod");
        }
      }
    } catch (IOException e) {
      LOG.warn("[GarryCraft] Lecture de {} impossible, chemin par défaut utilisé", config, e);
    }
    return props.getProperty("gmod_data", DEFAULT_GMOD_DATA).trim();
  }
}
