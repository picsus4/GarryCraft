package dev.garrycraft;

import net.minecraft.client.Minecraft;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * The Garry's Mod spawn menu (Q menu), opened from Minecraft.
 *
 * <p>"Q" = the key in place of the Q of a QWERTY keyboard, so A on an AZERTY keyboard.
 *
 * <p>Q held: the GMod window becomes clickable and comes to the front, GMod opens its real menu.
 * Q released: the menu closes and Minecraft takes back control and the mouse. Q is read at the
 * Windows level, so its release is seen even when GMod has control.
 */
public final class Menu {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  static boolean open;
  private static boolean mouseChangePending;

  private Menu() {}

  /** Render thread. playing = Minecraft active and in game. */
  static void poll(boolean playing) throws Throwable {
    // Key in place of the Q of a QWERTY keyboard (A on AZERTY), like the GMod menu.
    boolean q = Win32.physicalKeyDown(0x10);
    if (!open && q && playing) {
      open = true;
      mouseChangePending = true;
      Overlay.openMenu();
    } else if (open && !q) {
      open = false;
      mouseChangePending = true;
      Overlay.closeMenu();
    }
  }

  /**
   * Menu open: Minecraft releases the mouse (the cursor is used in the GMod menu). Menu closed:
   * Minecraft grabs it back, without needing a click. Called before the keys are handled.
   */
  static void applyMouse(Minecraft mc) {
    if (!mouseChangePending) return;
    mouseChangePending = false;
    String method = open ? "releaseMouse" : "grabMouse";
    try {
      Object mouse = mc.mouseHandler;
      mouse.getClass().getMethod(method).invoke(mouse);
    } catch (ReflectiveOperationException e) {
      LOG.warn("[GarryCraft] {} unavailable in this Minecraft version", method);
    }
  }
}
