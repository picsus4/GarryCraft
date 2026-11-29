package dev.garrycraft.mixin;

import com.mojang.blaze3d.pipeline.RenderTarget;
import dev.garrycraft.FrameLink;
import dev.garrycraft.Physgun;
import net.minecraft.client.renderer.GameRenderer;
import org.spongepowered.asm.mixin.Final;
import org.spongepowered.asm.mixin.Mixin;
import org.spongepowered.asm.mixin.Shadow;
import org.spongepowered.asm.mixin.injection.At;
import org.spongepowered.asm.mixin.injection.Inject;
import org.spongepowered.asm.mixin.injection.callback.CallbackInfo;

/**
 * - En mode armes, la main Minecraft n'est pas dessinée : l'arme de GMod la remplace.
 * - Compositing (cibles reprises d'EldenCraft pour Minecraft 26.3) : le monde est copié juste avant
 *   la main, et la main + le HUD à la fin de l'image.
 */
@Mixin(GameRenderer.class)
abstract class GameRendererMixin {
  @Shadow @Final private RenderTarget mainRenderTarget;

  @Inject(
      method = "renderLevel",
      at =
          @At(
              value = "INVOKE",
              target =
                  "Lnet/minecraft/client/renderer/GameRenderer;render3dHud(Lnet/minecraft/client/renderer/state/level/CameraRenderState;Lnet/minecraft/client/renderer/state/level/PlayerRenderState;Lnet/minecraft/client/renderer/state/OptionsRenderState;Z)V"),
      require = 0)
  private void garrycraft$captureWorld(CallbackInfo ci) {
    FrameLink.captureWorld(mainRenderTarget);
  }

  @Inject(method = "render", at = @At("TAIL"), require = 0)
  private void garrycraft$captureOverlay(CallbackInfo ci) {
    FrameLink.captureOverlay(mainRenderTarget);
  }

  // require = 0 : si ce nom change dans une future version, la main reste visible, sans planter.
  @Inject(method = "render3dHud", at = @At("HEAD"), cancellable = true, require = 0)
  private void garrycraft$hideHand(CallbackInfo ci) {
    if (Physgun.mode) ci.cancel();
  }
}
