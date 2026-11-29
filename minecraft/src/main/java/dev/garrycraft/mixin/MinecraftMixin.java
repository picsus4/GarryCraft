package dev.garrycraft.mixin;

import dev.garrycraft.Physgun;
import net.minecraft.client.Minecraft;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

/** En mode Physgun, les clics et la molette vont à Garry's Mod, pas à Minecraft. */
@Mixin(Minecraft.class)
abstract class MinecraftMixin {
  @Inject(method = "handleKeybinds", at = @At("HEAD"))
  private void garrycraft$physgunInput(CallbackInfo ci) {
    Physgun.beforeKeybinds((Minecraft) (Object) this);
  }
}
