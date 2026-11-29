package dev.garrycraft;

import net.minecraft.server.level.ServerPlayer;
import net.minecraft.tags.DamageTypeTags;
import net.minecraft.world.damagesource.DamageSource;

/**
 * Mode armes GMod (touche X) : une seule vie, celle des deux jeux (voir HealthSync).
 *
 * <ul>
 *   <li>Minecraft calcule lui-même les coups qu'il donne au joueur (armure, difficulté,
 *       invulnérabilité de quelques ticks entre deux coups...) : la vie qui baisse ici baisse aussi
 *       dans GMod (« HP »). Avant, le coup brut partait tel quel vers GMod, sans armure ni délai :
 *       on mourait en un ou deux coups.
 *   <li>Un coup qui tuerait le joueur Minecraft : il est sauvé comme par un totem (sans effet) et
 *       c'est le joueur GMod qui meurt (« KD ») ; à sa réapparition, la vie remonte des deux côtés.
 *   <li>Les tirs et explosions de GMod rejoués dans Minecraft (événements GMod) ne touchent pas le
 *       joueur Minecraft : GMod a déjà retiré la vie de son joueur.
 * </ul>
 */
public final class GmodHealth {
  /** Vrai pendant qu'on applique dans Minecraft un événement venu de GMod. */
  static boolean applyingGmodEvent;

  private GmodHealth() {}

  private static boolean weaponsMode() {
    return Physgun.mode && (ShmLink.gmodAlive() || Overlay.isAttached());
  }

  /** Début de ServerPlayer.hurtServer : vrai = coup annulé (déjà compté dans GMod). */
  public static boolean redirect(DamageSource source, float damage) {
    if (!weaponsMode()) return false;
    if (source.is(DamageTypeTags.BYPASSES_INVULNERABILITY)) return false; // vide, /kill
    return applyingGmodEvent;
  }

  /** LivingEntity.checkTotemDeathProtection : vrai = le joueur Minecraft ne meurt pas. */
  public static boolean saveFromDeath(Object entity, DamageSource source) {
    if (!(entity instanceof ServerPlayer player) || !weaponsMode()) return false;
    if (source.is(DamageTypeTags.BYPASSES_INVULNERABILITY)) return false;
    player.setHealth(1.0F);
    EventLink.sendToGmod("KD");
    return true;
  }
}
