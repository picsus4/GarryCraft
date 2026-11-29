package dev.garrycraft;

import java.util.Locale;
import net.minecraft.client.Minecraft;
import net.minecraft.world.item.ItemStack;

/**
 * L'outil tenu en main, résumé en un code pour GMod : type + 8 × matériau.
 *
 * <p>Type : 0 main, 1 pioche, 2 hache, 3 épée, 4 pelle, 5 houe, 6 masse ou trident, 7 autre objet.
 * Matériau : 0 aucun, 1 bois, 2 pierre, 3 fer, 4 or, 5 diamant, 6 netherite, 7 cuivre.
 *
 * <p>Lu d'après le nom de l'objet (« minecraft:diamond_pickaxe »), qui ne dépend pas des classes
 * internes de Minecraft (les outils n'ont plus de classe propre dans les versions récentes).
 */
final class Tools {
  private static Object lastItem;
  private static int lastCode;

  private Tools() {}

  static int heldCode() {
    Minecraft mc = Minecraft.getInstance();
    if (mc.player == null) return 0;
    ItemStack stack = mc.player.getMainHandItem();
    if (stack == null || stack.isEmpty()) return 0;
    Object item = stack.getItem();
    if (item == lastItem) return lastCode;
    String name = item.toString().toLowerCase(Locale.ROOT);
    int type = 7;
    if (name.contains("pickaxe")) type = 1;
    else if (name.contains("_axe") || name.endsWith(":axe")) type = 2;
    else if (name.contains("sword")) type = 3;
    else if (name.contains("shovel")) type = 4;
    else if (name.contains("_hoe")) type = 5;
    else if (name.contains("mace") || name.contains("trident")) type = 6;
    int tier = 0;
    if (type != 7) {
      if (name.contains("wooden")) tier = 1;
      else if (name.contains("stone")) tier = 2;
      else if (name.contains("iron")) tier = 3;
      else if (name.contains("golden")) tier = 4;
      else if (name.contains("diamond")) tier = 5;
      else if (name.contains("netherite")) tier = 6;
      else if (name.contains("copper")) tier = 7;
      else tier = 5; // masse, trident : aussi forts qu'un outil en diamant
    }
    lastItem = item;
    lastCode = type + 8 * tier;
    return lastCode;
  }
}
