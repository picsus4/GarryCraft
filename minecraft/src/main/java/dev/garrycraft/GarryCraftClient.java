package dev.garrycraft;

import net.fabricmc.api.ClientModInitializer;

public final class GarryCraftClient implements ClientModInitializer {
  @Override
  public void onInitializeClient() {
    PoseLink.init();
  }
}
