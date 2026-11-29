package dev.garrycraft;

import java.util.Locale;
import net.minecraft.client.Minecraft;
import net.minecraft.world.item.ItemStack;

/**
 * The tool held in hand, summed up in a code for GMod: type + 8 x material.
 *
 * <p>Type: 0 hand, 1 pickaxe, 2 axe, 3 sword, 4 shovel, 5 hoe, 6 mace or trident, 7 other item.
 * Material: 0 none, 1 wood, 2 stone, 3 iron, 4 gold, 5 diamond, 6 netherite, 7 copper.
 *
 * <p>Read from the item name ("minecraft:diamond_pickaxe"), which does not depend on Minecraft's
 * internal classes (tools no longer have their own class in recent versions).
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
      else tier = 5; // mace, trident: as strong as a diamond tool
    }
    lastItem = item;
    lastCode = type + 8 * tier;
    return lastCode;
  }
}
