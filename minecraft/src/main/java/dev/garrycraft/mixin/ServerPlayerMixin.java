package dev.garrycraft.mixin;

import dev.garrycraft.GmodHealth;
import net.minecraft.server.level.ServerLevel;
import net.minecraft.server.level.ServerPlayer;
import net.minecraft.world.damagesource.DamageSource;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

/** Mode armes GMod : les dégâts du joueur sont pour GMod (voir GmodHealth). */
@Mixin(ServerPlayer.class)
abstract class ServerPlayerMixin {
  @Inject(method = "hurtServer", at = @At("HEAD"), cancellable = true)
  private void garrycraft$gmodHealth(ServerLevel level, DamageSource source, float damage,
      CallbackInfoReturnable<Boolean> cir) {
    if (GmodHealth.redirect(source, damage)) cir.setReturnValue(false);
  }
}
