package dev.garrycraft;

import net.minecraft.server.level.ServerPlayer;
import net.minecraft.tags.DamageTypeTags;
import net.minecraft.world.damagesource.DamageSource;

/**
 * GMod weapons mode (X key): a single health, shared by both games (see HealthSync).
 *
 * <ul>
 *   <li>Minecraft computes the hits it deals to the player itself (armor, difficulty,
 *       a few ticks of invulnerability between two hits...): the health that drops here also drops
 *       in GMod ("HP"). Before, the raw hit went to GMod as is, without armor or delay:
 *       you died in one or two hits.
 *   <li>A hit that would kill the Minecraft player: it is saved as if by a totem (no effect) and
 *       the GMod player is the one who dies ("KD"); when it respawns, the health goes back up on both sides.
 *   <li>GMod shots and explosions replayed in Minecraft (GMod events) do not hit the
 *       Minecraft player: GMod already took the health from its player.
 * </ul>
 */
public final class GmodHealth {
  /** True while a GMod event is being applied in Minecraft. */
  static boolean applyingGmodEvent;

  private GmodHealth() {}

  private static boolean weaponsMode() {
    return Physgun.mode && (ShmLink.gmodAlive() || Overlay.isAttached());
  }

  /** Start of ServerPlayer.hurtServer: true = hit cancelled (already counted in GMod). */
  public static boolean redirect(DamageSource source, float damage) {
    if (!weaponsMode()) return false;
    if (source.is(DamageTypeTags.BYPASSES_INVULNERABILITY)) return false; // void, /kill
    return applyingGmodEvent;
  }

  /** LivingEntity.checkTotemDeathProtection: true = the Minecraft player does not die. */
  public static boolean saveFromDeath(Object entity, DamageSource source) {
    if (!(entity instanceof ServerPlayer player) || !weaponsMode()) return false;
    if (source.is(DamageTypeTags.BYPASSES_INVULNERABILITY)) return false;
    player.setHealth(1.0F);
    EventLink.sendToGmod("KD");
    return true;
  }
}
