package dev.garrycraft;

import net.minecraft.client.Minecraft;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Étape 4 : le vrai Physgun de Garry's Mod, piloté depuis Minecraft.
 *
 * <p>X active/désactive le mode armes de GMod. Dans ce mode, la souris et le clavier pilotent
 * l'arme GMod en main au lieu de Minecraft : clic gauche = tir principal (attraper au Physgun),
 * clic droit = tir secondaire (figer), R = recharger (libérer), molette = arme suivante ou
 * précédente (rapprocher / éloigner l'objet tenu au Physgun), touches 1 à 6 = emplacements. Minecraft ne casse ni ne pose de blocs, ne change pas
 * d'objet en main, et sa main est cachée pour laisser la place au Physgun.
 */
public final class Physgun {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");

  // Armes de GMod en main dès le départ ; X ramène la main Minecraft (casser / poser des blocs).
  public static boolean mode = true;
  static boolean attack; // clic gauche maintenu
  static boolean reload; // R maintenu
  static int secondaryCount; // appuis sur le clic droit
  static int wheel; // crans de molette cumulés (vers le haut = positif)
  static int slotCount; // appuis sur une touche 1 à 6 (choix d'emplacement d'arme)
  static int slot; // dernier emplacement choisi (1 à 6)

  private static boolean toggleHeld, secondaryHeld;
  private static final boolean[] digitHeld = new boolean[7];
  private static boolean digitDown;
  private static int lockedSlot = -1;

  private Physgun() {}

  /** Lecture des touches (thread de rendu) ; playing = Minecraft actif, en jeu, hors menu. */
  static void poll(boolean playing) throws Throwable {
    boolean x = playing && Win32.keyDown(0x58); // X
    if (x && !toggleHeld) {
      mode = !mode;
      lockedSlot = -1;
      LOG.info("[GarryCraft] Mode Physgun {}", mode ? "activé" : "désactivé");
    }
    toggleHeld = x;

    boolean on = mode && playing;
    // Bouton gauche : tir dans GMod, sauf quand on vise une porte, une trappe, un portillon, un
    // bouton ou un levier de Minecraft (le clic les ouvre / les actionne, voir beforeKeybinds).
    attack = on && Win32.keyDown(0x01); // bouton gauche
    reload = on && Win32.keyDown(0x52); // R
    // Bouton droit : tir secondaire / visée dans GMod, sauf sur une porte, une trappe, un
    // portillon, un bouton ou un levier de Minecraft (il l'ouvre / l'actionne, voir beforeKeybinds).
    boolean secondary = on && Win32.keyDown(0x02) && !aimInteractive; // bouton droit
    if (secondary && !secondaryHeld) secondaryCount++;
    secondaryHeld = secondary;

    // Touches 1 à 6 : emplacements d'armes de GMod (position physique de la rangée du haut).
    boolean any = false;
    for (int n = 1; n <= 6; n++) {
      boolean down = on && Win32.physicalKeyDown(0x01 + n); // codes de balayage 0x02 à 0x07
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
   * Appelé au début du traitement des touches de Minecraft. En mode Physgun : on vide les clics
   * d'attaque et d'utilisation (pas de bloc cassé ni posé), et la molette, qui changerait d'objet
   * en main, devient la molette du Physgun.
   */
  private static Boolean hudMode; // mode pour lequel l'affichage a été réglé
  private static boolean hiddenBefore;

  /**
   * Mode armes GMod : l'interface de Minecraft (barre d'objets, cœurs, viseur) est masquée, GMod
   * affiche la sienne (viseur, vie, munitions). Retour en mode Minecraft : elle revient.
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

  // Interface masquée (touche F1) : dans Minecraft 26.3, c'est Gui.hud (Hud.isHidden / toggle).
  private static boolean getHideGui(Minecraft mc) {
    return mc.gui != null && mc.gui.hud.isHidden();
  }

  private static void setHideGui(Minecraft mc, boolean hide) {
    if (mc.gui != null && mc.gui.hud.isHidden() != hide) mc.gui.hud.toggle();
  }

  private static final java.util.regex.Pattern GMOD_MODEL =
      java.util.regex.Pattern.compile("garrycraft_model\\s*:\\s*\"([^\"]+)\"");

  /** Modèle GMod porté par l'objet en main (item créé par GarryCraft), ou null. */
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
   * Main Minecraft (mode armes coupé) : clic droit sur un objet GMod = il va dans l'inventaire ;
   * clic droit avec un objet GMod en main = il est reposé là où on vise. Le clic ne sert alors
   * pas à Minecraft (pas de bloc posé), et le bras fait le geste de Minecraft.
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
   * Geste du bras de Minecraft. LivingEntity.swing a changé de paramètres selon les versions
   * (main seule ; main + animation + booléen...) : on cherche la bonne par réflexion ; à défaut,
   * pas de geste.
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
        // version suivante
      }
    }
  }

  static volatile boolean aimInteractive;
  private static final String[] INTERACTIVE = { "DoorBlock", "TrapDoorBlock", "FenceGateBlock", "ButtonBlock", "LeverBlock" };

  /** Le viseur de Minecraft est-il sur un bloc qu'on ouvre ou actionne ? (null sinon) */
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
    // Q ouvre le menu de GMod : il ne jette plus l'objet en main dans Minecraft.
    var dropKey = mc.options.keyDrop;
    while (dropKey.consumeClick()) {}
    dropKey.setDown(false);
    Menu.applyMouse(mc);
    // E : « utiliser » de GMod quand on vise un véhicule, un bouton ou un objet, ou au volant.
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
    // F : lampe torche de GMod, pas d'échange de main dans Minecraft.
    var swapKey = mc.options.keySwapOffhand;
    while (swapKey.consumeClick()) {}
    swapKey.setDown(false);
    // Clic droit sur une porte (trappe, portillon, bouton, levier) : on l'ouvre dans Minecraft.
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
      // Un chiffre choisit un emplacement d'arme (géré à part) ; sinon c'est la molette.
      if (!digitDown) {
        int delta = Math.floorMod(current - lockedSlot + 4, 9) - 4; // -4..+4, en tenant compte du tour
        wheel -= delta; // molette vers le haut = case précédente
      }
      inventory.setSelectedSlot(lockedSlot);
    }
  }
}
