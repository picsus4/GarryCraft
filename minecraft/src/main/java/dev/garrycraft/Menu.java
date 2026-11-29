package dev.garrycraft;

import net.minecraft.client.Minecraft;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Le menu de spawn de Garry's Mod (menu Q), ouvert depuis Minecraft.
 *
 * <p>« Q » = la touche à la place du Q d'un clavier QWERTY, donc A sur un clavier AZERTY.
 *
 * <p>Q maintenu : la fenêtre GMod devient cliquable et passe devant, GMod ouvre son vrai menu.
 * Q relâché : le menu se ferme et Minecraft reprend la main et la souris. Q est lu au niveau de
 * Windows, donc on voit son relâchement même quand c'est GMod qui a la main.
 */
public final class Menu {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");
  static boolean open;
  private static boolean mouseChangePending;

  private Menu() {}

  /** Thread de rendu. playing = Minecraft actif et en jeu. */
  static void poll(boolean playing) throws Throwable {
    // Touche à la place du Q d'un clavier QWERTY (A en AZERTY), comme le menu de GMod.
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
   * Menu ouvert : Minecraft lâche la souris (le curseur sert dans le menu GMod). Menu fermé :
   * Minecraft la reprend, sans qu'il faille cliquer. Appelé avant le traitement des touches.
   */
  static void applyMouse(Minecraft mc) {
    if (!mouseChangePending) return;
    mouseChangePending = false;
    String method = open ? "releaseMouse" : "grabMouse";
    try {
      Object mouse = mc.mouseHandler;
      mouse.getClass().getMethod(method).invoke(mouse);
    } catch (ReflectiveOperationException e) {
      LOG.warn("[GarryCraft] {} indisponible dans cette version de Minecraft", method);
    }
  }
}
