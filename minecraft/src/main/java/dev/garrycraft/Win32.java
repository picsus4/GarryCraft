package dev.garrycraft;

import java.lang.foreign.Arena;
import java.lang.foreign.FunctionDescriptor;
import java.lang.foreign.Linker;
import java.lang.foreign.MemorySegment;
import java.lang.foreign.SymbolLookup;
import java.lang.foreign.ValueLayout;
import java.lang.invoke.MethodHandle;
import java.nio.charset.StandardCharsets;

/** Les quelques fonctions Windows (user32) dont GarryCraft a besoin, appelées directement depuis Java. */
final class Win32 {
  static final MethodHandle findWindow, isWindow, foreground, threadProcessId, clientRect,
      clientToScreen, windowRect, getLong, setLong, setLayered, setPos, asyncKeyState, cursorInfo, clipCursor,
      postMessage, setForeground, keybdEvent, mapVirtualKey;

  static {
    Linker linker = Linker.nativeLinker();
    SymbolLookup user32 = SymbolLookup.libraryLookup("user32", Arena.global());
    var A = ValueLayout.ADDRESS;
    var I = ValueLayout.JAVA_INT;
    var L = ValueLayout.JAVA_LONG;
    var S = ValueLayout.JAVA_SHORT;
    findWindow = linker.downcallHandle(user32.find("FindWindowW").orElseThrow(), FunctionDescriptor.of(A, A, A));
    isWindow = linker.downcallHandle(user32.find("IsWindow").orElseThrow(), FunctionDescriptor.of(I, A));
    foreground = linker.downcallHandle(user32.find("GetForegroundWindow").orElseThrow(), FunctionDescriptor.of(A));
    threadProcessId = linker.downcallHandle(user32.find("GetWindowThreadProcessId").orElseThrow(), FunctionDescriptor.of(I, A, A));
    clientRect = linker.downcallHandle(user32.find("GetClientRect").orElseThrow(), FunctionDescriptor.of(I, A, A));
    clientToScreen = linker.downcallHandle(user32.find("ClientToScreen").orElseThrow(), FunctionDescriptor.of(I, A, A));
    windowRect = linker.downcallHandle(user32.find("GetWindowRect").orElseThrow(), FunctionDescriptor.of(I, A, A));
    getLong = linker.downcallHandle(user32.find("GetWindowLongPtrW").orElseThrow(), FunctionDescriptor.of(L, A, I));
    setLong = linker.downcallHandle(user32.find("SetWindowLongPtrW").orElseThrow(), FunctionDescriptor.of(L, A, I, L));
    setLayered = linker.downcallHandle(user32.find("SetLayeredWindowAttributes").orElseThrow(), FunctionDescriptor.of(I, A, I, ValueLayout.JAVA_BYTE, I));
    setPos = linker.downcallHandle(user32.find("SetWindowPos").orElseThrow(), FunctionDescriptor.of(I, A, A, I, I, I, I, I));
    asyncKeyState = linker.downcallHandle(user32.find("GetAsyncKeyState").orElseThrow(), FunctionDescriptor.of(S, I));
    cursorInfo = linker.downcallHandle(user32.find("GetCursorInfo").orElseThrow(), FunctionDescriptor.of(I, A));
    clipCursor = linker.downcallHandle(user32.find("GetClipCursor").orElseThrow(), FunctionDescriptor.of(I, A));
    postMessage = linker.downcallHandle(user32.find("PostMessageW").orElseThrow(), FunctionDescriptor.of(I, A, I, L, L));
    setForeground = linker.downcallHandle(user32.find("SetForegroundWindow").orElseThrow(), FunctionDescriptor.of(I, A));
    mapVirtualKey = linker.downcallHandle(user32.find("MapVirtualKeyW").orElseThrow(), FunctionDescriptor.of(I, I, I));
    keybdEvent = linker.downcallHandle(user32.find("keybd_event").orElseThrow(),
        FunctionDescriptor.ofVoid(ValueLayout.JAVA_BYTE, ValueLayout.JAVA_BYTE, I, L));
  }

  /**
   * Met une fenêtre au premier plan. Windows ne l'autorise qu'au programme qui a reçu la dernière
   * saisie : un appui-relâché simulé de la touche Alt lève cette restriction (astuce classique).
   */
  static boolean bringToFront(long window) throws Throwable {
    if ((int) setForeground.invoke(hwnd(window)) != 0) return true;
    keybdEvent.invoke((byte) 0x12, (byte) 0, 0, 0L); // Alt enfoncé
    int ok = (int) setForeground.invoke(hwnd(window));
    keybdEvent.invoke((byte) 0x12, (byte) 0, 0x2, 0L); // Alt relâché
    return ok != 0;
  }

  /** Envoie WM_ACTIVATEAPP : « ton application est active » (true) ou non (false). */
  static void tellActive(long window, boolean active) throws Throwable {
    int ignored = (int) postMessage.invoke(hwnd(window), 0x001C, active ? 1L : 0L, 0L);
  }

  /**
   * En jeu, Minecraft enferme la souris dans sa fenêtre (ClipCursor). Dans un menu ou le chat, la
   * souris est libre : la zone autorisée redevient tout l'écran. Contrairement au curseur visible,
   * ce test ne dépend pas de ce qu'affiche Garry's Mod par-dessus.
   */
  static boolean mouseCapturedBy(long window) throws Throwable {
    try (Arena a = Arena.ofConfined()) {
      MemorySegment clip = a.allocate(16);
      if ((int) clipCursor.invoke(clip) == 0) return false;
      int cl = clip.get(ValueLayout.JAVA_INT, 0), ct = clip.get(ValueLayout.JAVA_INT, 4);
      int cr = clip.get(ValueLayout.JAVA_INT, 8), cb = clip.get(ValueLayout.JAVA_INT, 12);
      MemorySegment rect = a.allocate(16);
      int ignored = (int) clientRect.invoke(hwnd(window), rect);
      MemorySegment origin = a.allocate(8);
      ignored = (int) clientToScreen.invoke(hwnd(window), origin);
      int wl = origin.get(ValueLayout.JAVA_INT, 0), wt = origin.get(ValueLayout.JAVA_INT, 4);
      int wr = wl + rect.get(ValueLayout.JAVA_INT, 8), wb = wt + rect.get(ValueLayout.JAVA_INT, 12);
      // Zone de capture entièrement à l'intérieur de la fenêtre Minecraft (à 2 pixels près).
      return cl >= wl - 2 && ct >= wt - 2 && cr <= wr + 2 && cb <= wb + 2;
    }
  }

  private Win32() {}

  static MemorySegment hwnd(long address) {
    return MemorySegment.ofAddress(address);
  }

  /** Fenêtre au premier plan (0 si aucune). */
  static long foregroundWindow() throws Throwable {
    return ((MemorySegment) foreground.invoke()).address();
  }

  /** La fenêtre au premier plan appartient-elle à ce processus (donc à Minecraft) ? */
  static boolean ownedByThisProcess(long window) throws Throwable {
    if (window == 0) return false;
    try (Arena a = Arena.ofConfined()) {
      MemorySegment pid = a.allocate(4);
      int ignored = (int) threadProcessId.invoke(hwnd(window), pid);
      return Integer.toUnsignedLong(pid.get(ValueLayout.JAVA_INT, 0)) == ProcessHandle.current().pid();
    }
  }

  static long findWindowByClass(String className) throws Throwable {
    try (Arena a = Arena.ofConfined()) {
      MemorySegment cls = a.allocateFrom(ValueLayout.JAVA_BYTE, (className + "\0").getBytes(StandardCharsets.UTF_16LE));
      return ((MemorySegment) findWindow.invoke(cls, MemorySegment.NULL)).address();
    }
  }

  /**
   * Touche à une position physique du clavier (code de balayage), quelle que soit la disposition :
   * 0x10 = position du Q en QWERTY, qui est le A en AZERTY. C'est la touche du menu de GMod et
   * de « jeter » dans Minecraft.
   */
  static boolean physicalKeyDown(int scanCode) throws Throwable {
    int vk = (int) mapVirtualKey.invoke(scanCode, 1); // MAPVK_VSC_TO_VK
    return vk != 0 && keyDown(vk);
  }

  static boolean keyDown(int virtualKey) throws Throwable {
    return ((short) asyncKeyState.invoke(virtualKey) & 0x8000) != 0;
  }

  /** En jeu, Minecraft cache le curseur ; dans un menu ou le chat, il est visible. */
  static boolean cursorVisible() throws Throwable {
    try (Arena a = Arena.ofConfined()) {
      MemorySegment info = a.allocate(24); // CURSORINFO : cbSize, flags, hCursor, ptScreenPos
      info.set(ValueLayout.JAVA_INT, 0, 24);
      if ((int) cursorInfo.invoke(info) == 0) return true;
      return (info.get(ValueLayout.JAVA_INT, 4) & 0x1) != 0; // CURSOR_SHOWING
    }
  }
}
