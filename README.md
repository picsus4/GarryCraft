<h1 align="center">
  <img src="docs/media/logo.png" alt="GarryCraft" width="720">
</h1>

<p align="center"><b>Garry's Mod, rendered and played inside Minecraft.</b></p>

<p align="center">
  <a href="https://github.com/picsus4/GarryCraft/releases/latest"><img alt="Download latest release" src="https://img.shields.io/badge/download-latest%20release-1194f6?style=for-the-badge&labelColor=1b1f24"></a>
</p>

<p align="center">
  <img alt="Garry's Mod x86-64" src="https://img.shields.io/badge/Garry%27s%20Mod-x86--64-f47c20?labelColor=1b1f24">
  <img alt="Minecraft Java 26.3" src="https://img.shields.io/badge/Minecraft%20Java-26.3-3c8527?labelColor=1b1f24">
  <img alt="Windows 10 | 11 x64" src="https://img.shields.io/badge/Windows-10%20%7C%2011%20x64-0078d6?labelColor=1b1f24">
  <a href="LICENSE"><img alt="License MIT" src="https://img.shields.io/badge/license-MIT-8b5cf6?labelColor=1b1f24"></a>
</p>

GarryCraft fuses two games running side by side on the same PC. **Minecraft 26.3** (with Fabric) provides the world: terrain, blocks, mobs, the player and the lighting. **Garry's Mod** provides physics, props, the Physgun, the Tool Gun, weapons, NPCs and Workshop addons. The two images are merged pixel by pixel: a GMod barrel rolls across Minecraft blocks, hides behind a Minecraft fence, and a GMod NPC gets lit by a Minecraft torch.

> [!WARNING]
> **GarryCraft is an early experimental project and far from finished.** Expect bugs, visual glitches, missing features and the occasional crash of either game. Back up any Minecraft world or GMod save you care about before playing with it. Windows 10/11 only; you need to own Minecraft: Java Edition and Garry's Mod (Steam). Bug reports are very welcome: open an issue with the output of `Diagnostic GarryCraft.cmd`.

## Preview

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/media/body-mode.webp" alt="Third-person body mode with a Workshop addon" width="100%">
      <h3>🎮 Play as your GMod character</h3>
      <p>Workshop addons that drive the whole player model work as-is: run, roll and aim in third person, with Garry's Mod animations, on Minecraft terrain.</p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/media/spawn-menu.webp" alt="GMod spawn menu and Tool Gun on Minecraft terrain" width="100%">
      <h3>🧰 The full spawn menu</h3>
      <p>Open the Garry's Mod spawn menu from Minecraft and use the Tool Gun, props, NPCs and every installed Workshop addon right in your world.</p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/media/physgun.webp" alt="Physgun holding a Workshop NPC above Minecraft blocks" width="100%">
      <h3>🔫 Physgun everything</h3>
      <p>Grab props, NPCs and Minecraft mobs with the Physgun. Minecraft blocks are solid for GMod physics, so things land, roll and collide for real.</p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/media/night.webp" alt="Night in Minecraft with a GMod weapon lit by the world" width="100%">
      <h3>🌙 One shared light</h3>
      <p>Minecraft's sky, torches and day/night cycle light the GMod models and weapons, so both games look like a single picture.</p>
    </td>
  </tr>
</table>

## Contents

- [Preview](#preview)
- [Features](#features)
- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Installation](#installation)
- [Launching the game](#launching-the-game)
- [In-game controls](#in-game-controls)
- [Repository layout](#repository-layout)
- [Building from source](#building-from-source)
- [Troubleshooting](#troubleshooting)
- [Known limitations](#known-limitations)
- [Technologies](#technologies)
- [License and credits](#license-and-credits)

## Features

- **One single image**: the compositor (a ReShade add-on inside GMod) draws the Minecraft image behind the GMod scene, together with Minecraft's real depth buffer. GMod objects are hidden behind blocks pixel by pixel, even behind fences or leaves.
- **Minecraft terrain becomes physical in GMod**: props fall, roll and bounce on blocks (slabs, stairs and fences included), up to 160 blocks around the player.
- **Every GMod weapon** (weapons mode, X key): Physgun, Tool Gun, Gravity Gun, Half-Life 2 weapons and addon weapons, driven from Minecraft, with GMod's spawn menu (Q).
- **Both worlds affect each other**: explosions break blocks, Minecraft mobs get hit by GMod weapons, GMod NPCs walk on the terrain (generated navmesh), redstone, doors and levers work.
- **Shared health**: consistent damage between the two games, death and respawn in GMod, creative mode makes you invisible and invulnerable to NPCs.
- **Shared lighting**: GMod objects take Minecraft's light (day, night, torches), and GMod lamps, fire and flashlight light up Minecraft.
- **GMod vehicles**: Minecraft follows the vehicle, camera included.
- **GMod body mode**: weapons that drive the whole body (Metal Gear Solid V: crawling, climbing, diving, over-the-shoulder camera) make the GMod player walk, and Minecraft follows it with smooth interpolation.
- **Workshop compatibility**: for addons, the Minecraft terrain is "the world" (traces, impacts, portals, decals).
- **Third-person view** (F5): the actual GMod player model is drawn, animated from the Minecraft player's movement.

## How it works

```mermaid
flowchart LR
    subgraph GM["Garry's Mod x86-64 (local game)"]
        ADDON["Lua addon + C++ module<br/>(camera, terrain, physics,<br/>weapons, NPCs)"]
        COMP["Compositor<br/>(ReShade add-on, D3D9)"]
        ADDON -- "GMod scene" --> COMP
    end

    subgraph MC["Minecraft Java 26.3"]
        MOD["Fabric mod<br/>(integrated server + client)"]
    end

    MOD -- "camera pose, keys, terrain,<br/>mobs, light, health, events" --> ADDON
    ADDON -- "props, vehicles, explosions,<br/>damage, GMod lights" --> MOD
    MOD -- "world image, depth, HUD" --> COMP
```

<sub>Two shared-memory channels connect the games: <code>Local\GarryCraftLink1</code> for game data and <code>Local\GarryCraftFrame3</code> for the Minecraft frame.</sub>

1. **The Minecraft mod** (`minecraft/`) publishes every frame the camera pose, the keys, the blocks around the player, the mobs, the lighting and game events. It also copies Minecraft's color image and depth.
2. **The GMod module** (`gmodmodule/`) gives the Lua addon access to the shared memory.
3. **The GMod addon** (`gmod/garrycraft/`) puts GMod's camera exactly on Minecraft's, builds the physical terrain, syncs weapons, health, light, mobs and vehicles, and clears GMod's background with a key color.
4. **The compositor** (`compositor/`, a ReShade add-on for Direct3D 9) replaces that key color with the Minecraft image and writes Minecraft's depth into GMod's depth buffer.
5. **The GMod window** sits exactly on top of the Minecraft window; Minecraft keeps the keyboard and mouse.

The full step-by-step development log (in French) is in [docs/DEVELOPMENT-LOG.fr.md](docs/DEVELOPMENT-LOG.fr.md).

## Requirements

| Item | Version |
|---|---|
| Windows | 10 or 11, 64-bit |
| Minecraft: Java Edition | 26.3 (Microsoft account) |
| Garry's Mod | Steam, 64-bit (x86-64) branch required |
| Internet connection | for the first install (Java, Prism Launcher, ReShade, Minecraft) |

Java 25, Prism Launcher and ReShade are downloaded automatically by the installer (pinned versions, SHA-256 checked) into `%LOCALAPPDATA%\GarryCraft`. Nothing else is installed system-wide.

## Installation

> [!IMPORTANT]
> You need to **own both games**: **Garry's Mod** on Steam (64-bit **x86-64** branch, set in Steam → Garry's Mod → Properties → Betas) and **Minecraft: Java Edition 26.3**. GarryCraft is **single-player only, on one PC**: a local Garry's Mod game and a single-player Minecraft world running side by side. Online GMod servers and Minecraft multiplayer (LAN or server) are not supported and break the link between the two games.

1. Download the project (**Code → Download ZIP** on GitHub) and extract it, for example to `Downloads\garrycraft`.
2. Close Minecraft, Prism Launcher and Garry's Mod.
3. Double-click **`Install GarryCraft.cmd`**. The installer:
   - finds Garry's Mod (Steam);
   - installs Java 25 and Prism Launcher into `%LOCALAPPDATA%\GarryCraft`;
   - builds the Minecraft mod (a few minutes the first time);
   - creates the **"GarryCraft"** Minecraft instance (Fabric, 1920x1080);
   - installs the addon, the module and the compositor into Garry's Mod.
4. In Prism Launcher, sign in with your Microsoft account the first time.
5. In Garry's Mod, **Options → Video**: resolution **1920x1080** (the same as Minecraft), **Windowed** mode, antialiasing **None**.

After every project update, just run `Install GarryCraft.cmd` again.

## Launching the game

- **`Launch GarryCraft.cmd`** launches the Minecraft instance, then Garry's Mod on `gm_flatgrass`, and creates a "GarryCraft" desktop shortcut.
- **`Open Prism Launcher.cmd`** opens Prism Launcher and creates a desktop shortcut.
- **`Launch Minecraft.cmd`** launches only the Minecraft instance.

Then join a Minecraft world and click inside its window: the GMod window snaps onto it by itself.

## In-game controls

| Key (in Minecraft) | Action |
|---|---|
| <kbd>X</kbd> | Toggle GMod weapons mode |
| <kbd>Left mouse</kbd> / <kbd>Right mouse</kbd> | Shoot / aim (weapons mode); right-click a door or lever to use it |
| <kbd>1</kbd> – <kbd>6</kbd> / wheel | Pick a GMod weapon |
| <kbd>Q</kbd> (hold) | GMod spawn menu |
| <kbd>F</kbd> | GMod flashlight (weapons mode); switch shoulder with MGSV |
| <kbd>E</kbd> / <kbd>V</kbd> | GMod "use" (vehicles, buttons) when aiming at a GMod object |
| <kbd>G</kbd> / <kbd>H</kbd> | Drop a GMod prop / clean everything up |
| <kbd>Ctrl</kbd> | Sprint (there is no hunger in weapons mode) |
| <kbd>F5</kbd> | Third-person view with the GMod player model |

## Repository layout

```
garrycraft/
├── Install GarryCraft.cmd        automatic installer (runs scripts/installer.ps1)
├── Launch GarryCraft.cmd         launches Minecraft + Garry's Mod
├── Launch Minecraft.cmd          launches Minecraft only
├── Open Prism Launcher.cmd       opens Prism Launcher
├── Diagnostic GarryCraft.cmd     gathers logs into a file on the desktop
├── minecraft/                    Fabric mod (Java 25, Gradle, mixins)
│   └── src/main/java/dev/garrycraft/
├── gmod/garrycraft/              Garry's Mod addon (Lua)
│   └── lua/{autorun,entities}/
├── gmodmodule/                   GMod binary Lua module (C++), prebuilt DLLs included
├── compositor/                   ReShade add-on (C++, Direct3D 9), prebuilt binary included
├── scripts/                      installer and diagnostic (PowerShell)
└── docs/DEVELOPMENT-LOG.fr.md    development log (French)
```

The prebuilt Windows binaries (`compositor/GarryCraft.addon64`, `gmodmodule/gm*_garrycraft_win64.dll`) are committed so that installing does not require a C++ compiler.

Everything in the project (scripts, in-game messages, code comments) is in English, except the development log.

## Building from source

**Minecraft mod** (Windows, Java 25):

```bat
cd minecraft
gradlew.bat build
```

The mod is written to `minecraft\build\libs\`.

**Compositor and GMod module** (Linux, clang + lld + MinGW headers, no C runtime):

```sh
cd compositor && ./build.sh     # → compositor/build/GarryCraft.addon64
cd gmodmodule && ./build.sh     # → gmodmodule/build/gm{cl,sv}_garrycraft_win64.dll
```

Then copy the output files over the prebuilt binaries.

## Troubleshooting

- **Black screen in Minecraft**: the GMod window does not cover Minecraft. Check that both are 1920x1080 and click inside Minecraft.
- **GMod objects are not hidden behind blocks**: the compositor is not running. Re-run the installer with GMod closed, then check `GarrysMod\bin\win64\ReShade.log` (lines starting with `GarryCraft:`).
- **Reporting a problem**: run `Diagnostic GarryCraft.cmd`, which collects the useful logs into a file on your desktop.

Useful logs:

- Minecraft: `%LOCALAPPDATA%\GarryCraft\prism\instances\GarryCraft\.minecraft\logs\latest.log` (lines with `[GarryCraft]`)
- Garry's Mod: `garrysmod\console.log` and `garrysmod\data\garrycraft\journal.txt`
- Compositor: `GarrysMod\bin\win64\ReShade.log`

## Known limitations

- Windows only (Win32 windows, Direct3D 9, Windows shared memory).
- Both windows must have the same size (1920x1080 at most).
- Keys that some addons read directly from the keyboard (for example the MGSV menus) do not reach GMod, because Minecraft has the keyboard focus.
- Through a GMod portal you see the GMod map, not Minecraft.
- Some Workshop addons depend on bases or content you have to install separately (TFA Base, Portal content…).

## Technologies

- **Java 25**, Fabric Loader 0.19.5, Fabric Loom, Mixin, Foreign Function & Memory API (Win32 calls without JNI)
- **Lua** (Garry's Mod GLua)
- **C++** without a standard library, built with clang for Windows x64: GMod Lua module, ReShade 6.x add-on (Direct3D 9, HLSL shaders compiled at runtime with `d3dcompiler_47`)
- **PowerShell** and `.cmd` scripts for installation
- Prism Launcher, ReShade 6.8.0

## License and credits

GarryCraft is released under the [MIT License](LICENSE).

- Inspired by [minecraft-crossover-bridge](https://github.com/justbustin/minecraft-crossover-bridge) (MIT, justbustin), which runs Minecraft inside other games.
- Parts of the frame export and the ReShade setup are adapted from [EldenCraft](https://github.com/SocketByte/EldenCraft) (MIT, SocketByte).
- The Gradle wrapper comes from the Gradle project (Apache 2.0).
- Minecraft is a trademark of Mojang/Microsoft, Garry's Mod of Facepunch Studios. GarryCraft is not affiliated with either and ships none of their files.
