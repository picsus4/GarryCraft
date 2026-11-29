package dev.garrycraft;

import static dev.garrycraft.Win32.hwnd;

import java.lang.foreign.Arena;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.ValueLayout;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Step 2: puts the Garry's Mod window exactly on the Minecraft play area.
 *
 * <p>GMod paints its background in a near-black key color (1, 0, 1). Here, this color is made transparent
 * ("layered" window with a color key), clicks go through to Minecraft and GMod is kept
 * in front as long as Minecraft is the active window. Result: GMod props
 * are shown on top of the Minecraft image.
 */
public final class Overlay {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");

  private static final int GWL_EXSTYLE = -20;
  private static final long WS_EX_TRANSPARENT = 0x20L;
  private static final long WS_EX_NOACTIVATE = 0x08000000L;
  private static final long WS_EX_LAYERED = 0x80000L;
  private static final long OVERLAY_STYLES = WS_EX_LAYERED | WS_EX_TRANSPARENT | WS_EX_NOACTIVATE;
  private static final int LWA_COLORKEY = 0x1;
  // Key color = near black (1, 0, 1). On a near-black background, the Physgun beam and glows
  // (which add up to the background) keep their real color; with a magenta background, they
  // turned pink. COLORREF = 0x00BBGGRR.
  private static final int KEY_COLOR = 0x00010001;
  private static final int SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOACTIVATE = 0x10, SWP_SHOWWINDOW = 0x40;
  private static final MemorySegment HWND_TOPMOST = MemorySegment.ofAddress(-1L);
  private static final MemorySegment HWND_NOTOPMOST = MemorySegment.ofAddress(-2L);

  private static boolean disabled, hookInstalled;
  private static long minecraft; // Minecraft HWND (found the first time it is in the foreground)
  private static long gmod; // Garry's Mod HWND (0 until found)
  private static long nextUpdate;
  private static boolean attached;

  /** Is the GMod window placed on Minecraft (GMod in game)? */
  static boolean isAttached() {
    return attached && !disabled;
  }

  /** The GMod addon rewrites gmod_en_jeu.txt 4 times per second while in game. */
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

  /** Called on the render thread, every frame; only works 10 times per second. */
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
        if (minecraft == 0) return; // wait for Minecraft to be the active window
      }
      if (gmod == 0 || (int) Win32.isWindow.invoke(hwnd(gmod)) == 0) {
        gmod = Win32.findWindowByClass("Valve001"); // Source engine game window
        lastX = Integer.MIN_VALUE;
        attached = false;
        if (gmod == 0) return;
      }
      // GMod in the main menu or loading: its window stays normal and clickable.
      boolean inGame = gmodInGame();
      if (inGame && !attached) {
        attach();
        attached = true;
        lastX = Integer.MIN_VALUE;
      } else if (!inGame && attached) {
        detach();
        attached = false;
        LOG.info("[GarryCraft] GMod is no longer in game: its window becomes normal again");
      }
      if (attached) follow();
    } catch (Throwable t) {
      disabled = true;
      LOG.error("[GarryCraft] Overlay disabled after an error", t);
    }
  }

  private static boolean fitted;

  /**
   * Minecraft window always borderless, at the top of the screen and centered;
   * GMod (same size, borderless window) sits on top of it.
   */
  private static void fitToScreen() {
    if (fitted) return;
    var mc = net.minecraft.client.Minecraft.getInstance();
    if (mc == null || mc.getWindow() == null) return;
    long win = mc.getWindow().handle();
    if (win == 0) return;
    fitted = true;
    // Minecraft 26.3 uses SDL3 for its window.
    long flags = org.lwjgl.sdl.SDLVideo.SDL_GetWindowFlags(win);
    if ((flags & 0x1L) != 0 || (flags & 0x80L) != 0) return; // fullscreen or maximized: leave it alone
    try (org.lwjgl.system.MemoryStack stack = org.lwjgl.system.MemoryStack.stackPush()) {
      java.nio.IntBuffer w = stack.mallocInt(1), h = stack.mallocInt(1);
      java.nio.IntBuffer top = stack.mallocInt(1), left = stack.mallocInt(1), bottom = stack.mallocInt(1),
          right = stack.mallocInt(1);
      if (!org.lwjgl.sdl.SDLVideo.SDL_GetWindowSize(win, w, h)) return;
      if (!org.lwjgl.sdl.SDLVideo.SDL_GetWindowBordersSize(win, top, left, bottom, right)) {
        top.put(0, 31); // usual Windows value if SDL does not know
        left.put(0, 0); bottom.put(0, 0); right.put(0, 0);
      }
      int display = org.lwjgl.sdl.SDLVideo.SDL_GetDisplayForWindow(win);
      org.lwjgl.sdl.SDL_Rect bounds = org.lwjgl.sdl.SDL_Rect.malloc(stack);
      if (display == 0 || !org.lwjgl.sdl.SDLVideo.SDL_GetDisplayBounds(display, bounds)) return;
      int outerW = w.get(0) + left.get(0) + right.get(0), outerH = h.get(0) + top.get(0) + bottom.get(0);
      // Always borderless (user's choice), at the top of the screen and centered.
      org.lwjgl.sdl.SDLVideo.SDL_SetWindowBordered(win, false);
      int x = bounds.x() + Math.max(0, (bounds.w() - w.get(0)) / 2);
      org.lwjgl.sdl.SDLVideo.SDL_SetWindowPosition(win, x, bounds.y());
      lastX = Integer.MIN_VALUE; // GMod moves to the new position
      LOG.info("[GarryCraft] Minecraft window {}x{} borderless, at the top of the screen (borders {} px)",
          w.get(0), h.get(0), outerH - h.get(0) + outerW - w.get(0));
    }
  }

  /** Is Minecraft the active window? (also used for the G and H keys) */
  static boolean minecraftFocused() throws Throwable {
    long front = Win32.foregroundWindow();
    return front != 0 && (front == minecraft || Win32.ownedByThisProcess(front));
  }

  private static void attach() throws Throwable {
    MemorySegment h = hwnd(gmod);
    long style = (long) Win32.getLong.invoke(h, GWL_EXSTYLE);
    long ignored = (long) Win32.setLong.invoke(h, GWL_EXSTYLE, style | OVERLAY_STYLES);
    int ok = (int) Win32.setLayered.invoke(h, KEY_COLOR, (byte) 0, LWA_COLORKEY);
    LOG.info("[GarryCraft] Garry's Mod window found, overlay {}", ok != 0 ? "active" : "refused by Windows");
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
      MemorySegment point = a.allocate(8); // (0, 0) of the Minecraft content, in screen coordinates
      ignored = (int) Win32.clientToScreen.invoke(mc, point);
      x = point.get(ValueLayout.JAVA_INT, 0);
      y = point.get(ValueLayout.JAVA_INT, 4);
      ignored = (int) Win32.clientRect.invoke(gm, rect);
      gw = rect.get(ValueLayout.JAVA_INT, 8);
      gh = rect.get(ValueLayout.JAVA_INT, 12);
      // GMod in a bordered window: SetWindowPos places the corner of the window (title bar
      // included); we offset it so that its content lands exactly on Minecraft's.
      MemorySegment gPoint = a.allocate(8);
      ignored = (int) Win32.clientToScreen.invoke(gm, gPoint);
      ignored = (int) Win32.windowRect.invoke(gm, rect);
      x -= gPoint.get(ValueLayout.JAVA_INT, 0) - rect.get(ValueLayout.JAVA_INT, 0);
      y -= gPoint.get(ValueLayout.JAVA_INT, 4) - rect.get(ValueLayout.JAVA_INT, 4);
    }
    String warning = (gw != w || gh != h)
        ? String.format("Minecraft is %dx%d but Garry's Mod is %dx%d: use the same resolution for both", w, h, gw, gh)
        : "";
    if (!warning.equals(lastSizeWarning)) {
      lastSizeWarning = warning;
      if (!warning.isEmpty()) LOG.warn("[GarryCraft] {}", warning);
    }

    // Q menu open: GMod has control and must stay in front of Minecraft.
    boolean onTop = Win32.foregroundWindow() == minecraft || menuOpen;
    covering = onTop && gw == w && gh == h;
    if (onTop == lastOnTop && x == lastX && y == lastY && w == lastW && h == lastH) return;
    lastOnTop = onTop;
    lastX = x; lastY = y; lastW = w; lastH = h;
    // Minecraft active: GMod goes in front of it. Otherwise: GMod goes right behind Minecraft.
    int ignored = (int) Win32.setPos.invoke(gm, onTop ? HWND_TOPMOST : HWND_NOTOPMOST,
        x, y, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
    if (!onTop) ignored = (int) Win32.setPos.invoke(gm, mc, x, y, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE);
  }

  static boolean menuOpen;

  /**
   * Is GMod placed in front of Minecraft, at the same size? Otherwise (Minecraft in the background,
   * different sizes), Minecraft keeps its normal image instead of clearing it for GMod: no more
   * black screen.
   */
  private static volatile boolean covering;

  static boolean covering() {
    return covering && isAttached();
  }

  /** Q pressed: GMod becomes clickable and comes to the front to show its menu. */
  static void openMenu() {
    if (menuOpen || gmod == 0) return;
    try {
      MemorySegment h = hwnd(gmod);
      long style = (long) Win32.getLong.invoke(h, GWL_EXSTYLE);
      long ignored = (long) Win32.setLong.invoke(h, GWL_EXSTYLE, style & ~(WS_EX_TRANSPARENT | WS_EX_NOACTIVATE));
      menuOpen = true;
      lastX = Integer.MIN_VALUE; // force repositioning (in front of Minecraft)
      boolean front = Win32.bringToFront(gmod);
      LOG.info("[GarryCraft] Q menu opened{}", front ? "" : " (Windows refused to bring GMod to the front)");
    } catch (Throwable t) {
      LOG.error("[GarryCraft] Could not open the menu", t);
    }
  }

  /** Q released: GMod becomes click-through again, Minecraft takes back control. */
  static void closeMenu() {
    if (!menuOpen) return;
    menuOpen = false;
    try {
      MemorySegment h = hwnd(gmod);
      long style = (long) Win32.getLong.invoke(h, GWL_EXSTYLE);
      long ignored = (long) Win32.setLong.invoke(h, GWL_EXSTYLE, style | OVERLAY_STYLES);
      lastX = Integer.MIN_VALUE;
      boolean front = minecraft != 0 && Win32.bringToFront(minecraft);
      LOG.info("[GarryCraft] Q menu closed{}", front ? "" : " (click in Minecraft to take back control)");
    } catch (Throwable t) {
      LOG.error("[GarryCraft] Could not close the menu", t);
    }
  }

  /** When Minecraft closes, GMod becomes a normal, clickable window again. */
  private static void detach() {
    if (gmod == 0) return;
    try {
      MemorySegment h = hwnd(gmod);
      if ((int) Win32.isWindow.invoke(h) == 0) return;
      long style = (long) Win32.getLong.invoke(h, GWL_EXSTYLE);
      long ignored = (long) Win32.setLong.invoke(h, GWL_EXSTYLE, style & ~OVERLAY_STYLES);
      int ignored2 = (int) Win32.setPos.invoke(h, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE);
    } catch (Throwable ignored) {
      // Minecraft is closing: nothing else to do.
    }
  }
}
