package dev.garrycraft.mixin;

import dev.garrycraft.GmodHealth;
import net.minecraft.world.damagesource.DamageSource;
import net.minecraft.world.entity.LivingEntity;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfoReturnable;

/** Mode armes GMod : un coup mortel dans Minecraft tue le joueur GMod, pas le joueur Minecraft. */
@Mixin(LivingEntity.class)
abstract class LivingEntityMixin {
  @Inject(method = "checkTotemDeathProtection", at = @At("HEAD"), cancellable = true)
  private void garrycraft$gmodDeath(DamageSource source, CallbackInfoReturnable<Boolean> cir) {
    if (GmodHealth.saveFromDeath(this, source)) cir.setReturnValue(true);
  }
}
