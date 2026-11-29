package dev.garrycraft;

import static dev.garrycraft.Win32.hwnd;

import java.lang.foreign.Arena;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.ValueLayout;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Étape 2 : pose la fenêtre de Garry's Mod pile sur la zone de jeu de Minecraft.
 *
 * <p>GMod peint son fond dans une couleur clé presque noire (1, 0, 1). Ici, on rend cette couleur transparente
 * (fenêtre « layered » avec couleur clé), on laisse passer les clics vers Minecraft et on garde GMod
 * au premier plan tant que Minecraft est la fenêtre active. Résultat : les props de GMod
 * s'affichent par-dessus l'image de Minecraft.
 */
public final class Overlay {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");

  private static final int GWL_EXSTYLE = -20;
  private static final long WS_EX_TRANSPARENT = 0x20L;
  private static final long WS_EX_NOACTIVATE = 0x08000000L;
  private static final long WS_EX_LAYERED = 0x80000L;
  private static final long OVERLAY_STYLES = WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE;
  private static final int LWA_COLORKEY = 0x1;
  // Couleur clé = presque noir (1, 0, 1). Sur un fond presque noir, le rayon et les lueurs du
  // Physgun (qui s'additionnent au fond) gardent leur vraie couleur ; avec un fond magenta, ils
  // devenaient roses. COLORREF = 0x00BBGGRR.
  private static final int KEY_COLOR = 0x00010001;
  private static final int SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOACTIVATE = 0x10, SWP_SHOWWINDOW = 0x40;
  private static final MemorySegment HWND_TOPMOST = MemorySegment.ofAddress(-1L);
  private static final MemorySegment HWND_NOTOPMOST = MemorySegment.ofAddress(-2L);

  private static boolean disabled, hookInstalled;
  private static long minecraft; // HWND de Minecraft (trouvé la première fois qu'il est au premier plan)
  private static long gmod; // HWND de Garry's Mod (0 tant qu'il n'est pas trouvé)
  private static long nextUpdate;
  private static boolean attached;

  /** La fenêtre de GMod est-elle posée sur Minecraft (GMod en jeu) ? */
  static boolean isAttached() {
    return attached && !disabled;
  }

  /** L'addon GMod réécrit gmod_en_jeu.txt 4 fois par seconde tant qu'il est en jeu. */
  private static boolean gmodInGame() {
    try {
      var file = PoseLink.gmodFolder == null ? null : PoseLink.gmodFolder.resolve("gmod_en_jeu.txt");
      if (file == null || !java.nio.file.Files.exists(file)) return false;
      long age = System.currentTimeMillis() - java.nio.file.Files.getLastModifiedTime(file).toMillis();
      return age < 1500;
    } catch (java.io.IOException e) {
      return false;
    }
  }
  private static boolean lastOnTop;
  private static int lastX = Integer.MIN_VALUE, lastY, lastW, lastH;
  private static String lastSizeWarning = "";

  private Overlay() {}

  /** Appelé sur le thread de rendu, à chaque image ; ne travaille que 10 fois par seconde. */
  public static void tick() {
    if (disabled) return;
    long now = System.nanoTime();
    if (now < nextUpdate) return;
    nextUpdate = now + 100_000_000L;
    try {
      if (!hookInstalled) {
        hookInstalled = true;
        Runtime.getRuntime().addShutdownHook(new Thread(Overlay::detach, "garrycraft-overlay-restore"));
      }
      if (minecraft == 0 || (int) Win32.isWindow.invoke(hwnd(minecraft)) == 0) {
        long front = Win32.foregroundWindow();
        minecraft = Win32.ownedByThisProcess(front) ? front : 0;
        if (minecraft == 0) return; // on attend que Minecraft soit la fenêtre active
      }
      if (gmod == 0 || (int) Win32.isWindow.invoke(hwnd(gmod)) == 0) {
        gmod = Win32.findWindowByClass("Valve001"); // fenêtre de jeu des moteurs Source
        lastX = Integer.MIN_VALUE;
        attached = false;
        if (gmod == 0) return;
      }
      // GMod au menu principal ou en chargement : sa fenêtre reste normale et cliquable.
      boolean inGame = gmodInGame();
      if (inGame && !attached) {
        attach();
        attached = true;
        lastX = Integer.MIN_VALUE;
      } else if (!inGame && attached) {
        detach();
        attached = false;
        LOG.info("[GarryCraft] GMod n'est plus en jeu : sa fenêtre redevient normale");
      }
      if (attached) follow();
    } catch (Throwable t) {
      disabled = true;
      LOG.error("[GarryCraft] Superposition désactivée suite à une erreur", t);
    }
  }

  private static boolean fitted;

  /**
   * Fenêtre de Minecraft toujours sans bordure (« borderless »), en haut de l'écran et centrée ;
   * GMod (même taille, fenêtré sans bordure) se pose dessus.
   */
  private static void fitToScreen() {
    if (fitted) return;
    var mc = net.minecraft.client.Minecraft.getInstance();
    if (mc == null || mc.getWindow() == null) return;
    long win = mc.getWindow().handle();
    if (win == 0) return;
    fitted = true;
    // Minecraft 26.3 utilise SDL3 pour sa fenêtre.
    long flags = org.lwjgl.sdl.SDLVideo.SDL_GetWindowFlags(win);
    if ((flags & 0x1L) != 0 || (flags & 0x80L) != 0) return; // plein écran ou agrandie : on ne touche à rien
    try (org.lwjgl.system.MemoryStack stack = org.lwjgl.system.MemoryStack.stackPush()) {
      java.nio.IntBuffer w = stack.mallocInt(1), h = stack.mallocInt(1);
      java.nio.IntBuffer top = stack.mallocInt(1), left = stack.mallocInt(1), bottom = stack.mallocInt(1),
          right = stack.mallocInt(1);
      if (!org.lwjgl.sdl.SDLVideo.SDL_GetWindowSize(win, w, h)) return;
      if (!org.lwjgl.sdl.SDLVideo.SDL_GetWindowBordersSize(win, top, left, bottom, right)) {
        top.put(0, 31); // valeur habituelle de Windows si SDL ne sait pas
        left.put(0, 0); bottom.put(0, 0); right.put(0, 0);
      }
      int display = org.lwjgl.sdl.SDLVideo.SDL_GetDisplayForWindow(win);
      org.lwjgl.sdl.SDL_Rect bounds = org.lwjgl.sdl.SDL_Rect.malloc(stack);
      if (display == 0 || !org.lwjgl.sdl.SDLVideo.SDL_GetDisplayBounds(display, bounds)) return;
      int outerW = w.get(0) + left.get(0) + right.get(0), outerH = h.get(0) + top.get(0) + bottom.get(0);
      // Toujours sans bordure (choix de l'utilisateur), en haut de l'écran et centrée.
      org.lwjgl.sdl.SDLVideo.SDL_SetWindowBordered(win, false);
      int x = bounds.x() + Math.max(0, (bounds.w() - w.get(0)) / 2);
      org.lwjgl.sdl.SDLVideo.SDL_SetWindowPosition(win, x, bounds.y());
      lastX = Integer.MIN_VALUE; // GMod se recale sur la nouvelle position
      LOG.info("[GarryCraft] Fenêtre Minecraft {}x{} sans bordure, en haut de l'écran (bordures {} px)",
          w.get(0), h.get(0), outerH - h.get(0) + outerW - w.get(0));
    }
  }

  /** Minecraft est-il la fenêtre active ? (utilisé aussi pour les touches G et H) */
  static boolean minecraftFocused() throws Throwable {
    long front = Win32.foregroundWindow();
    return front != 0 && (front == minecraft || Win32.ownedByThisProcess(front));
  }

  private static void attach() throws Throwable {
    MemorySegment h = hwnd(gmod);
    long style = (long) Win32.getLong.invoke(h, GWL_EXSTYLE);
    long ignored = (long) Win32.setLong.invoke(h, GWL_EXSTYLE, style | OVERLAY_STYLES);
    int ok = (int) Win32.setLayered.invoke(h, KEY_COLOR, (byte) 0, LWA_COLORKEY);
    LOG.info("[GarryCraft] Fenêtre Garry's Mod trouvée, superposition {}", ok != 0 ? "active" : "refusée par Windows");
  }

  private static void follow() throws Throwable {
    MemorySegment mc = hwnd(minecraft);
    MemorySegment gm = hwnd(gmod);
    int x, y, w, h, gw, gh;
    try (Arena a = Arena.ofConfined()) {
      MemorySegment rect = a.allocate(16);
      int ignored = (int) Win32.clientRect.invoke(mc, rect);
      w = rect.get(ValueLayout.JAVA_INT, 8);
      h = rect.get(ValueLayout.JAVA_INT, 12);
      MemorySegment point = a.allocate(8); // (0, 0) du contenu de Minecraft, en coordonnées écran
      ignored = (int) Win32.clientToScreen.invoke(mc, point);
      x = point.get(ValueLayout.JAVA_INT, 0);
      y = point.get(ValueLayout.JAVA_INT, 4);
      ignored = (int) Win32.clientRect.invoke(gm, rect);
      gw = rect.get(ValueLayout.JAVA_INT, 8);
      gh = rect.get(ValueLayout.JAVA_INT, 12);
      // GMod en fenêtre avec bordure : SetWindowPos place le coin de la fenêtre (barre de titre
      // comprise) ; on décale pour que son contenu tombe pile sur celui de Minecraft.
      MemorySegment gPoint = a.allocate(8);
      ignored = (int) Win32.clientToScreen.invoke(gm, gPoint);
      ignored = (int) Win32.windowRect.invoke(gm, rect);
      x -= gPoint.get(ValueLayout.JAVA_INT, 0) - rect.get(ValueLayout.JAVA_INT, 0);
      y -= gPoint.get(ValueLayout.JAVA_INT, 4) - rect.get(ValueLayout.JAVA_INT, 4);
    }
    String warning = (gw != w || gh != h)
        ? String.format("Minecraft fait %dx%d mais Garry's Mod %dx%d : mets la même résolution aux deux", w, h, gw, gh)
        : "";
    if (!warning.equals(lastSizeWarning)) {
      lastSizeWarning = warning;
      if (!warning.isEmpty()) LOG.warn("[GarryCraft] {}", warning);
    }

    // Menu Q ouvert : GMod a la main et doit rester devant Minecraft.
    boolean onTop = Win32.foregroundWindow() == minecraft || menuOpen;
    covering = onTop && gw == w && gh == h;
    if (onTop == lastOnTop && x == lastX && y == lastY && w == lastW && h == lastH) return;
    lastOnTop = onTop;
    lastX = x; lastY = y; lastW = w; lastH = h;
    // Minecraft actif : GMod passe devant lui. Sinon : GMod se range juste derrière Minecraft.
    int ignored = (int) Win32.setPos.invoke(gm, onTop ? HWND_TOPMOST : HWND_NOTOPMOST,
        x, y, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
    if (!onTop) ignored = (int) Win32.setPos.invoke(gm, mc, x, y, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE);
  }

  static boolean menuOpen;

  /**
   * GMod est-il posé devant Minecraft, à la même taille ? Sinon (Minecraft en arrière-plan,
   * tailles différentes), Minecraft garde son image normale au lieu de la vider pour GMod : plus
   * d'écran noir.
   */
  private static volatile boolean covering;

  static boolean covering() {
    return covering && isAttached();
  }

  /** Q enfoncé : GMod devient cliquable et passe au premier plan pour afficher son menu. */
  static void openMenu() {
    if (menuOpen || gmod == 0) return;
    try {
      MemorySegment h = hwnd(gmod);
      long style = (long) Win32.getLong.invoke(h, GWL_EXSTYLE);
      long ignored = (long) Win32.setLong.invoke(h, GWL_EXSTYLE, style & ~(WS_EX_TRANSPARENT | WS_EX_NOACTIVATE));
      menuOpen = true;
      lastX = Integer.MIN_VALUE; // forcer le repositionnement (devant Minecraft)
      boolean front = Win32.bringToFront(gmod);
      LOG.info("[GarryCraft] Menu Q ouvert{}", front ? "" : " (Windows a refusé de passer GMod devant)");
    } catch (Throwable t) {
      LOG.error("[GarryCraft] Ouverture du menu impossible", t);
    }
  }

  /** Q relâché : GMod redevient transparent aux clics, Minecraft reprend la main. */
  static void closeMenu() {
    if (!menuOpen) return;
    menuOpen = false;
    try {
      MemorySegment h = hwnd(gmod);
      long style = (long) Win32.getLong.invoke(h, GWL_EXSTYLE);
      long ignored = (long) Win32.setLong.invoke(h, GWL_EXSTYLE, style | OVERLAY_STYLES);
      lastX = Integer.MIN_VALUE;
      boolean front = minecraft != 0 && Win32.bringToFront(minecraft);
      LOG.info("[GarryCraft] Menu Q fermé{}", front ? "" : " (clique dans Minecraft pour reprendre la main)");
    } catch (Throwable t) {
      LOG.error("[GarryCraft] Fermeture du menu impossible", t);
    }
  }

  /** À la fermeture de Minecraft, GMod redevient une fenêtre normale et cliquable. */
  private static void detach() {
    if (gmod == 0) return;
    try {
      MemorySegment h = hwnd(gmod);
      if ((int) Win32.isWindow.invoke(h) == 0) return;
      long style = (long) Win32.getLong.invoke(h, GWL_EXSTYLE);
      long ignored = (long) Win32.setLong.invoke(h, GWL_EXSTYLE, style & ~OVERLAY_STYLES);
      int ignored2 = (int) Win32.setPos.invoke(h, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE);
    } catch (Throwable ignored) {
      // Minecraft se ferme : rien d'autre à faire.
    }
  }
}
