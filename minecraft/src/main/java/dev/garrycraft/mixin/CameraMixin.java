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

/** After every camera update (once per frame), its pose is published for GMod. */
@Mixin(Camera.class)
abstract class CameraMixin {
  @Shadow
  protected abstract void setPosition(double x, double y, double z);

  /** Before: if driving a GMod vehicle, the player is placed in the seat. */
  @Inject(method = "update", at = @At("HEAD"))
  private void garrycraft$drive(DeltaTracker tracker, CallbackInfo ci) {
    DriveLink.beforeCamera();
  }

  @Inject(method = "update", at = @At("TAIL"))
  private void garrycraft$publish(DeltaTracker tracker, CallbackInfo ci) {
    // GMod body mode: the addon camera (over the shoulder, MGSV...) replaces Minecraft's.
    if (DriveLink.bodyCamera()) setPosition(DriveLink.camX(), DriveLink.camY(), DriveLink.camZ());
    PoseLink.publish((Camera) (Object) this);
    Overlay.tick();
  }
}
