package dev.garrycraft.mixin;

import dev.garrycraft.DriveLink;
import dev.garrycraft.Overlay;
import dev.garrycraft.PoseLink;
import net.minecraft.client.Camera;
import net.minecraft.client.DeltaTracker;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

/** Après chaque mise à jour de la caméra (une fois par image), on publie sa pose pour GMod. */
@Mixin(Camera.class)
abstract class CameraMixin {
  @Shadow
  protected abstract void setPosition(double x, double y, double z);

  /** Avant : si on conduit un véhicule GMod, le joueur est placé sur le siège. */
  @Inject(method = "update", at = @At("HEAD"))
  private void garrycraft$drive(DeltaTracker tracker, CallbackInfo ci) {
    DriveLink.beforeCamera();
  }

  @Inject(method = "update", at = @At("TAIL"))
  private void garrycraft$publish(DeltaTracker tracker, CallbackInfo ci) {
    // Mode corps GMod : la caméra de l'addon (à l'épaule, MGSV...) remplace celle de Minecraft.
    if (DriveLink.bodyCamera()) setPosition(DriveLink.camX(), DriveLink.camY(), DriveLink.camZ());
    PoseLink.publish((Camera) (Object) this);
    Overlay.tick();
  }
}
