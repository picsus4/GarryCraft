package dev.garrycraft;

import net.minecraft.client.Minecraft;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Step 4: the real Garry's Mod Physgun, driven from Minecraft.
 *
 * <p>X toggles GMod weapons mode. In this mode, the mouse and keyboard drive
 * the GMod weapon in hand instead of Minecraft: left click = primary fire (Physgun grab),
 * right click = secondary fire (freeze), R = reload (unfreeze), wheel = next or
 * previous weapon (move the object held with the Physgun closer / further), keys 1 to 6 = slots. Minecraft neither breaks nor places blocks, does not change
 * the item in hand, and its hand is hidden to make room for the Physgun.
 */
public final class Physgun {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");

  // GMod weapons in hand from the start; X brings back the Minecraft hand (break / place blocks).
  public static boolean mode = true;
  static boolean attack; // left click held
  static boolean reload; // R held
  static int secondaryCount; // right click presses
  static int wheel; // accumulated wheel notches (up = positive)
  static int slotCount; // presses on a key 1 to 6 (weapon slot choice)
  static int slot; // last chosen slot (1 to 6)

  private static boolean toggleHeld, secondaryHeld;
  private static final boolean[] digitHeld = new boolean[7];
  private static boolean digitDown;
  private static int lockedSlot = -1;

  private Physgun() {}

  /** Reads the keys (render thread); playing = Minecraft active, in game, not in a menu. */
  static void poll(boolean playing) throws Throwable {
    boolean x = playing && Win32.keyDown(0x58); // X
    if (x && !toggleHeld) {
      mode = !mode;
      lockedSlot = -1;
      LOG.info("[GarryCraft] Physgun mode {}", mode ? "on" : "off");
    }
    toggleHeld = x;

    boolean on = mode && playing;
    // Left button: fire in GMod, except when aiming at a Minecraft door, trapdoor, fence gate,
    // button or lever (the click opens / triggers it, see beforeKeybinds).
    attack = on && Win32.keyDown(0x01); // left button
    reload = on && Win32.keyDown(0x52); // R
    // Right button: secondary fire / aim in GMod, except on a Minecraft door, trapdoor,
    // fence gate, button or lever (it opens / triggers it, see beforeKeybinds).
    boolean secondary = on && Win32.keyDown(0x02) && !aimInteractive; // right button
    if (secondary && !secondaryHeld) secondaryCount++;
    secondaryHeld = secondary;

    // Keys 1 to 6: GMod weapon slots (physical position of the top row).
    boolean any = false;
    for (int n = 1; n <= 6; n++) {
      boolean down = on && Win32.physicalKeyDown(0x01 + n); // scan codes 0x02 to 0x07
      any |= down;
      if (down && !digitHeld[n]) {
        slot = n;
        slotCount++;
      }
      digitHeld[n] = down;
    }
    digitDown = any;
  }

  /**
   * Called at the start of Minecraft key handling. In Physgun mode: the attack and use
   * clicks are emptied (no block broken or placed), and the wheel, which would change the item
   * in hand, becomes the Physgun wheel.
   */
  private static Boolean hudMode; // mode the display was set for
  private static boolean hiddenBefore;

  /**
   * GMod weapons mode: the Minecraft interface (hotbar, hearts, crosshair) is hidden, GMod
   * shows its own (crosshair, health, ammo). Back in Minecraft mode: it comes back.
   */
  private static void applyHud(Minecraft mc) {
    if (hudMode != null && hudMode == mode) return;
    if (mode) {
      hiddenBefore = hudMode != null && getHideGui(mc);
      setHideGui(mc, true);
    } else if (hudMode != null) {
      setHideGui(mc, hiddenBefore);
    }
    hudMode = mode;
  }

  // Interface hidden (F1 key): in Minecraft 26.3, it is Gui.hud (Hud.isHidden / toggle).
  private static boolean getHideGui(Minecraft mc) {
    return mc.gui != null && mc.gui.hud.isHidden();
  }

  private static void setHideGui(Minecraft mc, boolean hide) {
    if (mc.gui != null && mc.gui.hud.isHidden() != hide) mc.gui.hud.toggle();
  }

  private static final java.util.regex.Pattern GMOD_MODEL =
      java.util.regex.Pattern.compile("garrycraft_model\\s*:\\s*\"([^\"]+)\"");

  /** GMod model carried by the item in hand (item created by GarryCraft), or null. */
  static String heldGmodModel(Minecraft mc) {
    var stack = mc.player.getMainHandItem();
    if (stack == null || stack.isEmpty()) return null;
    try {
      Object components = stack.getClass().getMethod("getComponents").invoke(stack);
      var m = GMOD_MODEL.matcher(String.valueOf(components));
      return m.find() ? m.group(1) : null;
    } catch (Exception e) {
      return null;
    }
  }

  /**
   * Minecraft hand (weapons mode off): right click on a GMod object = it goes into the inventory;
   * right click with a GMod object in hand = it is put back where you aim. The click then does
   * nothing in Minecraft (no block placed), and the arm makes the Minecraft gesture.
   */
  private static void inventoryClicks(Minecraft mc) {
    var useKey = mc.options.keyUse;
    String model = heldGmodModel(mc);
    boolean pickup = model == null && DriveLink.aimProp();
    if (model == null && !pickup) return;
    boolean clicked = false;
    while (useKey.consumeClick()) clicked = true;
    useKey.setDown(false);
    if (!clicked) return;
    EventLink.sendToGmod(pickup ? "PU" : "PL " + model);
    swingArm(mc.player);
  }

  /**
   * Minecraft arm gesture. LivingEntity.swing changed parameters between versions
   * (hand only; hand + animation + boolean...): the right one is found through reflection; otherwise,
   * no gesture.
   */
  private static void swingArm(net.minecraft.world.entity.LivingEntity player) {
    var hand = net.minecraft.world.InteractionHand.MAIN_HAND;
    for (var m : player.getClass().getMethods()) {
      if (!m.getName().equals("swing")) continue;
      Class<?>[] p = m.getParameterTypes();
      if (p.length == 0 || !p[0].isInstance(hand)) continue;
      Object[] args = new Object[p.length];
      args[0] = hand;
      boolean ok = true;
      for (int i = 1; i < p.length; i++) {
        if (p[i] == boolean.class) {
          args[i] = false;
        } else if (p[i].isEnum() && p[i].getEnumConstants().length > 0) {
          Object pick = p[i].getEnumConstants()[0];
          for (Object k : p[i].getEnumConstants()) {
            String n = ((Enum<?>) k).name();
            if (n.equals("DEFAULT") || n.equals("WHACK") || n.equals("SWING")) pick = k;
          }
          args[i] = pick;
        } else {
          ok = false;
        }
      }
      if (!ok) continue;
      try {
        m.invoke(player, args);
        return;
      } catch (Exception ignored) {
        // next version
      }
    }
  }

  static volatile boolean aimInteractive;
  private static final String[] INTERACTIVE = { "DoorBlock", "TrapDoorBlock", "FenceGateBlock", "ButtonBlock", "LeverBlock" };

  /** Is the Minecraft crosshair on a block that opens or can be triggered? (null otherwise) */
  private static net.minecraft.world.phys.BlockHitResult interactiveBlock(Minecraft mc) {
    if (!(mc.hitResult instanceof net.minecraft.world.phys.BlockHitResult hit) || mc.level == null) return null;
    if (hit.getType() != net.minecraft.world.phys.HitResult.Type.BLOCK) return null;
    var block = mc.level.getBlockState(hit.getBlockPos()).getBlock();
    for (Class<?> c = block.getClass(); c != null; c = c.getSuperclass()) {
      for (String n : INTERACTIVE) {
        if (c.getSimpleName().equals(n)) return hit;
      }
    }
    return null;
  }

  public static void beforeKeybinds(Minecraft mc) {
    // Q opens the GMod menu: it no longer drops the item in hand in Minecraft.
    var dropKey = mc.options.keyDrop;
    while (dropKey.consumeClick()) {}
    dropKey.setDown(false);
    Menu.applyMouse(mc);
    // E: GMod "use" when aiming at a vehicle, a button or an object, or when driving.
    if (DriveLink.wantsUse()) {
      var inventoryKey = mc.options.keyInventory;
      while (inventoryKey.consumeClick()) {}
      inventoryKey.setDown(false);
    }

    applyHud(mc);
    if (!mode && mc.player != null) inventoryClicks(mc);
    if (!mode || mc.player == null) {
      lockedSlot = -1;
      return;
    }
    var attackKey = mc.options.keyAttack;
    var useKey = mc.options.keyUse;
    // F: GMod flashlight, no hand swap in Minecraft.
    var swapKey = mc.options.keySwapOffhand;
    while (swapKey.consumeClick()) {}
    swapKey.setDown(false);
    // Right click on a door (trapdoor, fence gate, button, lever): it is opened in Minecraft.
    aimInteractive = interactiveBlock(mc) != null;
    if (aimInteractive && useKey.consumeClick()) {
      var hit = interactiveBlock(mc);
      if (hit != null && mc.gameMode != null) {
        mc.gameMode.useItemOn(mc.player, net.minecraft.world.InteractionHand.MAIN_HAND, hit);
        swingArm(mc.player);
      }
    }
    while (attackKey.consumeClick()) {}
    while (useKey.consumeClick()) {}
    attackKey.setDown(false);
    useKey.setDown(false);

    var inventory = mc.player.getInventory();
    int current = inventory.getSelectedSlot();
    if (lockedSlot < 0) {
      lockedSlot = current;
    } else if (current != lockedSlot) {
      // A digit picks a weapon slot (handled separately); otherwise it is the wheel.
      if (!digitDown) {
        int delta = Math.floorMod(current - lockedSlot + 4, 9) - 4; // -4..+4, taking the wrap-around into account
        wheel -= delta; // wheel up = previous slot
      }
      inventory.setSelectedSlot(lockedSlot);
    }
  }
}
