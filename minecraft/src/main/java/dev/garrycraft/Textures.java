package dev.garrycraft;

import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;

/**
 * Copies the Minecraft crack textures (destroy_stage_0 to 9) into the GMod data folder,
 * so that GMod objects crack like blocks when they are broken with a pickaxe.
 */
final class Textures {
  private static final Logger LOG = LoggerFactory.getLogger("garrycraft");

  private Textures() {}

  static void export(Path folder) {
    int copied = 0;
    for (int i = 0; i < 10; i++) {
      String name = "destroy_stage_" + i + ".png";
      String resource = "assets/minecraft/textures/block/" + name;
      try (InputStream in = Textures.class.getClassLoader().getResourceAsStream(resource)) {
        if (in == null) continue;
        byte[] png = in.readAllBytes();
        Path target = folder.resolve(name);
        if (!Files.exists(target) || Files.size(target) != png.length) {
          Files.write(target, png);
          copied++;
        }
      } catch (Exception e) {
        LOG.warn("[GarryCraft] Texture {} not copied", name, e);
      }
    }
    if (copied > 0) LOG.info("[GarryCraft] {} crack textures copied for GMod", copied);
    blocksFolder = folder.resolve("blocks");
    exportBlock("stone"); // GMod fallback texture
  }

  private static Path blocksFolder;

  /**
   * Copies the textures of a block for GMod (garrysmod/data/garrycraft/blocks/): name_side.png,
   * name_top.png and name_bottom.png, so that a detached block looks the same (log with its
   * rings on top, green grass on top and dirt underneath...). Returns false if none exists.
   */
  static boolean exportBlock(String name) {
    if (blocksFolder == null) return false;
    String side = first(name + "_side", name, name + "_front", name + "_0");
    if (side == null) return false;
    String top = first(name + "_top", name + "_end", name);
    if (top == null) top = side;
    String bottom = first(name + "_bottom");
    if (bottom == null) {
      bottom = name.equals("grass_block") || name.equals("mycelium") || name.equals("podzol")
          || name.equals("dirt_path") ? "dirt" : top;
    }
    return copy(side, name + "_side") & copy(top, name + "_top") & copy(bottom, name + "_bottom");
  }

  private static String first(String... candidates) {
    for (String c : candidates) {
      if (Textures.class.getClassLoader().getResource("assets/minecraft/textures/block/" + c + ".png") != null) {
        return c;
      }
    }
    return null;
  }

  private static boolean copy(String texture, String as) {
    Path target = blocksFolder.resolve(as + ".png");
    if (Files.exists(target)) return true;
    String resource = "assets/minecraft/textures/block/" + texture + ".png";
    try (InputStream in = Textures.class.getClassLoader().getResourceAsStream(resource)) {
      if (in == null) return false;
      Files.createDirectories(blocksFolder);
      Files.write(target, in.readAllBytes());
      return true;
    } catch (Exception e) {
      return false;
    }
  }
}
