package dev.garrycraft;

import java.util.Locale;
import java.util.UUID;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerPlayer;

/**
 * Vie synchronisée entre Minecraft et GMod (20 points = 100 dans GMod), dans les deux modes.
 *
 * <ul>
 *   <li>La vie du joueur Minecraft change ici (dégât en mode Minecraft, soin naturel, nourriture,
 *       potion, mort, réapparition) : « HP » part vers GMod, qui règle la vie de son joueur.
 *   <li>La vie du joueur GMod change là-bas (dégâts en mode armes, mort, réapparition) : GMod
 *       envoie « HS », appliqué ici par {@link #fromGmod}. Le joueur Minecraft ne meurt pas de la
 *       mort GMod (il garde au moins un demi-cœur), GMod a son propre écran de mort.
 * </ul>
 *
 * Chaque côté retient la valeur qu'il vient de recevoir pour ne pas la renvoyer (pas d'écho).
 */
public final class HealthSync {
  private static float lastSeen = -1, lastApplied = -1;
  private static Boolean lastCreative;

  private HealthSync() {}

  /** Sur le thread du serveur, 20 fois par seconde. */
  static void check(MinecraftServer server, UUID playerId) {
    ServerPlayer p = server.getPlayerList().getPlayer(playerId);
    if (p == null) return;
    // Mode créatif ou spectateur : le joueur GMod devient invulnérable et invisible pour les PNJ.
    boolean creative = p.isCreative() || p.isSpectator();
    if (lastCreative == null || creative != lastCreative) {
      lastCreative = creative;
      EventLink.sendToGmod(creative ? "GM 1" : "GM 0");
    }
    // Mode armes (X) : on vit selon les règles de GMod, sans faim. Avant, la faim baissait sans
    // qu'on puisse manger (clic droit pris par les armes, barre cachée) et bloquait la course (Ctrl).
    if (Physgun.mode && !creative && p.getFoodData().getFoodLevel() < 20) {
      p.getFoodData().setFoodLevel(20);
      p.getFoodData().setSaturation(5.0F);
    }
    float h = p.getHealth();
    if (Math.abs(h - lastSeen) < 0.01f) return;
    lastSeen = h;
    if (Math.abs(h - lastApplied) < 0.01f) return; // c'est nous qui venons de la régler
    lastApplied = -1;
    EventLink.sendToGmod(String.format(Locale.ROOT, "HP %.2f", h));
  }

  /** Événement « HS » de GMod : vie GMod (sur 100) → vie Minecraft. */
  static void fromGmod(MinecraftServer server, UUID playerId, double gmodHealth) {
    ServerPlayer p = server.getPlayerList().getPlayer(playerId);
    if (p == null || !p.isAlive()) return;
    float h = (float) Math.max(1.0, Math.min(p.getMaxHealth(), gmodHealth / 5.0));
    p.setHealth(h);
    lastApplied = p.getHealth();
    lastSeen = lastApplied;
  }
}
