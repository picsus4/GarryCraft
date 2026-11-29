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
 * Publishes the Minecraft camera pose into garrysmod/data/garrycraft/pose.txt.
 *
 * <p>Format (one ASCII line, always 192 bytes, padded with spaces):
 *
 * <pre>GC9 seq x y z yaw pitch fov firstPerson spawnCount clearCount
 *     weapons attack secondaryCount reload wheel menu slotCount slot ox oy oz keys
 *     bodyX bodyY bodyZ bodyYaw speed crouch E</pre>
 *
 * <p>body*: position of the feet and orientation of the player's body, horizontal speed (blocks per
 * tick), crouching: GMod draws its character there in third-person view (F5).
 *
 * <p>keys: driving and action keys for GMod, at their physical position (ZQSD on AZERTY):
 * 1 forward, 2 back, 4 left, 8 right, 16 space, 32 Shift, 64 GMod "use" (V, or E
 * when GMod aims at something usable), 128 left click with the Minecraft hand; bits 8 to 13:
 * tool in hand (see {@link Tools}); bits 14 to 19: player health (half hearts); bit 20: right click
 * held in weapons mode.
 *
 * <p>Physgun fields: see {@link Physgun}.
 *
 * <p>(ox, oy, oz) = terrain origin (see {@link TerrainLink}).
 *
 * x, y, z in blocks (Minecraft coordinates), yaw and pitch in degrees (Minecraft convention), fov =
 * vertical field of view in degrees. The final "E" lets GMod reject a line read while
 * it was being written. It is a deliberately simple transport from step 1; the shared
 * memory channel (ShmLink) is used instead when available.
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
          "[GarryCraft] Garry's Mod data folder not found: {}. Fix gmod_data in"
              + " config/garrycraft.properties, then restart Minecraft.",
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
      LOG.info("[GarryCraft] Camera pose published to {}", file);
    } catch (IOException e) {
      LOG.error("[GarryCraft] Could not open the pose file", e);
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
    if (bytes.length > LINE_BYTES - 1) return; // absurd coordinates: skip this frame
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
      // GMod may be reading the file right now: retry on the next frame.
    }
  }

  /** Number of the last published pose (that of the frame being drawn). */
  static long currentSeq() {
    return seq;
  }

  /**
   * A Minecraft frame was just published for the compositor: the exact pose it was
   * drawn with is written to pose_frame.txt. GMod draws with it when the
   * compositor is active: its objects stay aligned with the displayed world.
   */
  static void publishFramePose(long poseSeq) {
    int k = (int) (poseSeq % HISTORY);
    if (frameOut == null || historySeq[k] != poseSeq) return;
    ShmLink.write(ShmLink.POSE_FRAME, historyLine[k]);
    try {
      frameOut.seek(0);
      frameOut.write(historyLine[k]);
    } catch (IOException e) {
      // GMod may be reading the file: the next one will get through
    }
  }

  private static double bodyX, bodyY, bodyZ, bodySpeed;
  private static float bodyYaw;
  private static boolean bodyCrouch, bodyOnGround, bodyFlying, hiddenByUs;

  /**
   * Player body for GMod. In third-person view with GMod in game, Steve is made
   * invisible: the GMod character is drawn in its place.
   */
  private static void readBody(Camera camera) {
    var player = net.minecraft.client.Minecraft.getInstance().player;
    if (player == null) return;
    // Position and orientation interpolated between two ticks (like Minecraft rendering and the
    // camera): otherwise the body moves in jumps 20 times per second and seems to slide.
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

  /** LivingEntity.yBodyRot: body orientation (public field in Minecraft 26.3). */
  private static float bodyRotation(net.minecraft.world.entity.player.Player player) {
    return player.yBodyRot;
  }


  private static int spawnCount, clearCount, keys;

  // Physical positions (scan codes): W/Z, S, A/Q, D, space, left Shift, V.
  private static final int[] KEY_SCANS = {0x11, 0x1F, 0x1E, 0x20, 0x39, 0x2A, 0x2F};

  private static int readKeys() throws Throwable {
    int bits = 0;
    for (int i = 0; i < KEY_SCANS.length; i++) {
      if (Win32.physicalKeyDown(KEY_SCANS[i])) bits |= 1 << i;
    }
    // E (physical position): GMod "use" when it aims at something usable.
    if (DriveLink.wantsUse() && Win32.physicalKeyDown(0x12)) bits |= 64;
    // Left click with the Minecraft hand (weapons mode off): pickaxe, sword... hit on the
    // GMod objects and NPCs. Bits 8 to 13: the tool in hand.
    if (!Physgun.mode && Win32.keyDown(0x01)) bits |= 128;
    // Weapons mode: right click held (aiming, addon weapon zoom).
    if (Physgun.mode && Win32.keyDown(0x02) && !Physgun.aimInteractive) bits |= 1 << 20;
    // Weapons mode: F (physical position) = GMod flashlight.
    if (Physgun.mode && Win32.physicalKeyDown(0x21)) bits |= 1 << 21;
    // Weapons mode: left Ctrl (sprint) and left Alt (walk) for addons that drive the
    // GMod player body (Metal Gear Solid V...).
    if (Physgun.mode && Win32.physicalKeyDown(0x1D)) bits |= 1 << 22;
    if (Physgun.mode && Win32.physicalKeyDown(0x38)) bits |= 1 << 23;
    bits |= Tools.heldCode() << 8;
    // Bits 14 to 19: player health (0 to 40, in half hearts), shown by the GMod HUD.
    var player = net.minecraft.client.Minecraft.getInstance().player;
    if (player != null) bits |= Math.min(63, (int) Math.ceil(player.getHealth())) << 14;
    return bits;
  }
  private static boolean spawnHeld, clearHeld;
  private static String lastKeyState = "";
  private static boolean keyErrorLogged;

  /** G: spawn a GMod object in front of you. H: clean everything up. Outside menus and chat. */
  private static void pollKeys() {
    boolean g, h;
    try {
      long front = Win32.foregroundWindow();
      // In game: Minecraft is active and holds the mouse (or hides the cursor). In a menu or
      // the chat, the cursor is visible and free: G and H are ignored.
      boolean focused = Win32.ownedByThisProcess(front);
      boolean captured = focused && Win32.mouseCapturedBy(front);
      boolean cursorHidden = !Win32.cursorVisible();
      boolean playing = focused && (captured || cursorHidden);
      String state = "active=" + focused + " mouse_captured=" + captured
          + " cursor_hidden=" + cursorHidden + " => keys " + (playing ? "accepted" : "ignored");
      if (!state.equals(lastKeyState)) {
        lastKeyState = state;
        LOG.info("[GarryCraft] Minecraft state: {}", state);
      }
      keys = playing ? readKeys() : 0;
      g = playing && Win32.keyDown(0x47); // G key
      h = playing && Win32.keyDown(0x48); // H key
      Physgun.poll(playing);
      Menu.poll(playing);
    } catch (Throwable t) {
      if (!keyErrorLogged) {
        keyErrorLogged = true;
        LOG.error("[GarryCraft] Could not read the keys", t);
      }
      return;
    }
    if (g && !spawnHeld) {
      spawnCount++;
      LOG.info("[GarryCraft] G key: object requested from Garry's Mod (#{})", spawnCount);
    }
    if (h && !clearHeld) {
      clearCount++;
      LOG.info("[GarryCraft] H key: cleanup requested from Garry's Mod");
    }
    spawnHeld = g;
    clearHeld = h;
  }

  /** Reads config/garrycraft.properties, creating it with the default Steam path if needed. */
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
          props.store(w, "GarryCraft: path of the Garry's Mod garrysmod\\data folder");
        }
      }
    } catch (IOException e) {
      LOG.warn("[GarryCraft] Could not read {}, using the default path", config, e);
    }
    return props.getProperty("gmod_data", DEFAULT_GMOD_DATA).trim();
  }
}
