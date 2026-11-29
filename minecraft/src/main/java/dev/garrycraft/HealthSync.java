package dev.garrycraft;

import java.util.Locale;
import java.util.UUID;
import net.minecraft.server.MinecraftServer;
import net.minecraft.server.level.ServerPlayer;

/**
 * Health synced between Minecraft and GMod (20 points = 100 in GMod), in both modes.
 *
 * <ul>
 *   <li>The Minecraft player's health changes here (damage in Minecraft mode, natural healing, food,
 *       potion, death, respawn): "HP" goes to GMod, which sets its player's health.
 *   <li>The GMod player's health changes there (damage in weapons mode, death, respawn): GMod
 *       sends "HS", applied here by {@link #fromGmod}. The Minecraft player does not die from the
 *       GMod death (it keeps at least half a heart), GMod has its own death screen.
 * </ul>
 *
 * Each side remembers the value it just received so as not to send it back (no echo).
 */
public final class HealthSync {
  private static float lastSeen = -1, lastApplied = -1;
  private static Boolean lastCreative;

  private HealthSync() {}

  /** On the server thread, 20 times per second. */
  static void check(MinecraftServer server, UUID playerId) {
    ServerPlayer p = server.getPlayerList().getPlayer(playerId);
    if (p == null) return;
    // Creative or spectator mode: the GMod player becomes invulnerable and invisible to NPCs.
    boolean creative = p.isCreative() || p.isSpectator();
    if (lastCreative == null || creative != lastCreative) {
      lastCreative = creative;
      EventLink.sendToGmod(creative ? "GM 1" : "GM 0");
    }
    // Weapons mode (X): we live by GMod's rules, without hunger. Before, hunger dropped without
    // any way to eat (right click taken by the weapons, bar hidden) and blocked sprinting (Ctrl).
    if (Physgun.mode && !creative && p.getFoodData().getFoodLevel() < 20) {
      p.getFoodData().setFoodLevel(20);
      p.getFoodData().setSaturation(5.0F);
    }
    float h = p.getHealth();
    if (Math.abs(h - lastSeen) < 0.01f) return;
    lastSeen = h;
    if (Math.abs(h - lastApplied) < 0.01f) return; // we are the ones who just set it
    lastApplied = -1;
    EventLink.sendToGmod(String.format(Locale.ROOT, "HP %.2f", h));
  }

  /** GMod "HS" event: GMod health (out of 100) -> Minecraft health. */
  static void fromGmod(MinecraftServer server, UUID playerId, double gmodHealth) {
    ServerPlayer p = server.getPlayerList().getPlayer(playerId);
    if (p == null || !p.isAlive()) return;
    float h = (float) Math.max(1.0, Math.min(p.getMaxHealth(), gmodHealth / 5.0));
    p.setHealth(h);
    lastApplied = p.getHealth();
    lastSeen = lastApplied;
  }
}
