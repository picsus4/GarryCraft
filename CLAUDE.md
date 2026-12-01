# CLAUDE.md : GarryCraft

Garry's Mod rendu et jouable dans Minecraft 26.3 (Fabric). Les deux jeux tournent côte à côte sur le même PC Windows et leurs images sont fusionnées pixel par pixel.

Dépôt : https://github.com/picsus4/GarryCraft (public, licence MIT)

## Comment travailler avec l'utilisateur

- **Toujours répondre en français**, simplement, sans jargon inutile. Clavier AZERTY.
- L'utilisateur **teste en jeu** et renvoie des captures ou des vidéos. Toi, tu codes, compiles, installes et lis les journaux.
- Il veut que **ça marche du premier coup** : réfléchis et vérifie avant de livrer. **Mesure plutôt que deviner** : ajoute des messages de diagnostic, fais tester, lis les journaux, puis corrige la vraie cause.
- Si une correction casse quelque chose qui marchait : **reviens tout de suite** à la version qui marchait (git).
- Pas d'avertissements juridiques ni de rappels de copyright : ce sont des projets personnels.
- Ne supprime rien d'important sans le dire. Ne publie jamais de secrets.

## Architecture

```
Minecraft 26.3 + Fabric ──(mémoire partagée Local\GarryCraftLink1 + fichiers txt)──▶ GMod : addon Lua + module C++
                        ◀── props, véhicules, explosions, dégâts, lumières ────────
Minecraft (image + profondeur + HUD) ──(Local\GarryCraftFrame3)──▶ Compositeur ReShade (D3D9) dans GMod
```

| Dossier | Rôle |
|---|---|
| `minecraft/` | Mod Fabric (Java 25, Gradle, Loom, mixins). Package `dev.garrycraft`. Un `*Link.java` par canal (PoseLink, TerrainLink, MobLink, EventLink, FrameLink, DriveLink, LightLink, RedstoneLink…). |
| `gmod/garrycraft/lua/` | Addon GMod. `autorun/client/` (caméra, corps, lumière, impacts, grab), `autorun/server/` (monde, terrain physique, événements, navmesh, sauvegarde), `entities/` (garrycraft_block, garrycraft_mob, garrycraft_terrain). |
| `gmodmodule/` | Module binaire Lua `gm*_garrycraft_win64.dll` : donne au Lua l'accès à la mémoire partagée. |
| `compositor/` | Add-on ReShade 6.8.0 pour Direct3D 9 (`GarryCraft.addon64`) : remplace la couleur clé de GMod par l'image de Minecraft et écrit sa profondeur. |
| `scripts/` | `installer.ps1` (installe tout) et `diagnostic.ps1`. |
| `*.cmd` | Install / Launch GarryCraft, Launch Minecraft, Open Prism Launcher, Diagnostic. |
| `docs/DEVELOPMENT-LOG.fr.md` | Journal de développement détaillé (en français) : lis-le pour l'historique des choix. |

## Emplacements sur le PC

- Projet : `%USERPROFILE%\Downloads\garrycraft` (copie de travail, pas forcément un clone git : vérifie avec `git status`, sinon clone le dépôt).
- Garry's Mod : `C:\Program Files (x86)\Steam\steamapps\common\GarrysMod`
  - addon : `garrysmod\addons\garrycraft\lua\...`
  - module : `garrysmod\lua\bin\gmcl_garrycraft_win64.dll` et `gmsv_garrycraft_win64.dll`
  - compositeur : `bin\win64\garrycraft-addons\GarryCraft.addon64` (ReShade = `bin\win64\d3d9.dll`)
- Outils installés : `%LOCALAPPDATA%\GarryCraft\outils\` (JDK 25 : `jdk-25.0.4.1+1`, Prism : `prism-11.1.1`)
- Instance Minecraft : `%LOCALAPPDATA%\GarryCraft\prism\instances\GarryCraft\.minecraft` (mod dans `mods\garrycraft-*.jar`)

## Compiler, installer, tester

- **Tout installer** : lance `Install GarryCraft.cmd`, avec GMod et Minecraft **fermés**. Il compile le mod Java (`gradlew.bat build`), le copie dans l'instance et installe l'addon, le module et le compositeur.
- **Mod Java seul** : dans `minecraft\`, avec `JAVA_HOME` = le JDK 25 ci-dessus, lance `.\gradlew.bat build --no-daemon`. Le jar sort dans `minecraft\build\libs\`. Copie-le dans `mods\` de l'instance, en supprimant l'ancien `garrycraft-*.jar`.
- **Lua seul** : copie les fichiers dans l'addon GMod, puis relance GMod (ou change de map).
- **C++** : `compositor/build.sh` et `gmodmodule/build.sh` compilent sous Linux (clang + lld + en-têtes mingw-w64, sans libc). Sous Windows, utilise les binaires déjà compilés du dépôt, ou installe LLVM et adapte les scripts. Un `.dll` / `.addon64` est **verrouillé tant que GMod tourne** : ferme GMod avant de le remplacer.
- **Vérifier avant de livrer** :
  - Java : la compilation Gradle doit passer.
  - Lua : `luac -p fichier.lua` si disponible. Cherche aussi les globales accidentelles et les `local` utilisés avant leur déclaration.
- **Lancer** : `Launch GarryCraft.cmd` (Minecraft, puis GMod sur `gm_flatgrass`). Les deux jeux en 1920x1080 ; GMod en fenêtré, antialiasing None.

## Journaux à lire

- GMod : `garrysmod\console.log` (lancé avec `-condebug`) et `garrysmod\data\garrycraft\journal.txt`
- Compositeur : `GarrysMod\bin\win64\ReShade.log` (lignes `GarryCraft:`)
- Minecraft : `...\.minecraft\logs\latest.log` (lignes `[GarryCraft]`)
- Plantages GMod : `GarrysMod\crashes\`
- `Diagnostic GarryCraft.cmd` rassemble tout dans un fichier sur le bureau.

## À ne jamais casser

- **Le protocole** entre les deux jeux : noms de mémoire partagée (`Local\GarryCraftLink1` = 16 emplacements de 1 Mio, `Local\GarryCraftFrame3`), noms de fichiers dans `garrysmod\data\garrycraft\` (`pose.txt`, `pose_frame.txt`, `gmod_en_jeu.txt`, `vehicle.txt`, `events.txt`, `mc_events.txt`, `props.txt`, `terrain.txt`, `terrain_far.txt`, `mobs.txt`, `npcs.txt`, `light.txt`, `redstone.txt`, `screen.txt`, `world.txt`) et les jetons de ligne (`GC9`, `GV3`, événements `LS/HS/KD/GM/GI/GB/GT/BD/N`…). Si tu changes un format, change **les deux côtés** en même temps et incrémente la version du jeton.
- Le dossier `%LOCALAPPDATA%\GarryCraft\outils` et le suffixe de sauvegarde `d3d9.dll.avant-garrycraft` : ils existent déjà chez l'utilisateur.

## Pièges connus

- Coordonnées : Minecraft (x, y, z) → Source (x, -z, y) × 40 (1 bloc = 40 unités Source), par rapport à l'origine.
- Minecraft 26.3 a une **profondeur inversée** (`Projection.getMatrix` échange proche et lointain). Copier la profondeur en OpenGL laisse le read buffer du FBO à `GL_NONE` : il faut le remettre sur `COLOR_ATTACHMENT0`.
- Minecraft 26.3 utilise **SDL3** (LWJGL `org.lwjgl.sdl`), pas GLFW.
- Ne jamais supposer znear/zfar de GMod : le moteur utilise ses propres valeurs (mesuré : znear 3, zfar ≈ 28378). Lis `render.GetViewSetup()`.
- Compositeur D3D9 : compile les shaders avec `d3dcompiler_47.dll` (`D3DCompile`), pas de bytecode écrit à la main. Évite les noms de macros Windows (`PLANES`, `SIZE`…).
- `HUDShouldDraw` qui renvoie false pour tout coupe aussi les HUD des addons. En mode armes, ne cache que CHudHealth, CHudBattery, CHudAmmo, CHudSecondaryAmmo, CHudCrosshair, CHudWeaponSelection.
- Fenêtre GMod : **fenêtrée avec bordures**. L'overlay compense la barre de titre (`GetWindowRect` + `ClientToScreen`). Ne remets pas `mat_setvideomode` dans l'autoexec : ça provoque l'écran noir.
- Mode corps GMod (`GC.BodyMode`, addons comme MGSV) : le joueur GMod marche et Minecraft suit via `vehicle.txt` (`GV3`), avec un tampon d'interpolation dans DriveLink. Les touches des addons passent par `hook.Run("PlayerBindPress", ...)`.
- Le code de Minecraft 26.3 utilise les noms Mojang : lis le vrai code source avant d'appeler une API (préfère l'appel direct à la réflexion).

## Git

- Commits avec l'adresse masquée : `git -c user.name=picsus4 -c user.email=picsus4@users.noreply.github.com commit ...` (jamais l'adresse personnelle de l'utilisateur).
- Après un changement C++ : recopie les binaires compilés dans `compositor/GarryCraft.addon64` et `gmodmodule/gm*_garrycraft_win64.dll` (ils sont versionnés pour que l'installation n'ait pas besoin de compilateur).
- Releases : v0.1.0 et v0.1.1 (English) existent. Pour une nouvelle version, crée un tag `v0.x.y` et une release avec des notes en anglais.
- Tout le code, les messages et les commentaires sont **en anglais**. Seul `docs/DEVELOPMENT-LOG.fr.md` est en français.

## État actuel (décembre 2026)

Fonctionne : image fusionnée avec occlusion au pixel près, terrain Minecraft physique dans GMod (160 blocs), toutes les armes GMod et le menu de spawn depuis Minecraft (touche X), vie, lumière, explosions, mobs, portes et redstone partagés, mode corps pour les addons du Workshop (MGSV), lampe torche façon GMod, blocs détachables au Physgun et au Gravity Gun (`requestDetach` dans `garrycraft_world.lua`, entité `garrycraft_block`).

Limites connues : Windows seulement ; les deux fenêtres à la même taille (1920x1080 max) ; solo uniquement ; certaines touches lues directement au clavier par des addons n'arrivent pas à GMod ; à travers un portail GMod on voit la map GMod.

## Prochaine grosse fonctionnalité proposée : les blocs physiques

Quand des blocs sont cassés ou explosent, ils deviennent de vrais cubes GMod qui tombent, roulent et rebondissent, au lieu de disparaître. La base existe déjà :

- `garrycraft_block` (`gmod/garrycraft/lua/entities/garrycraft_block.lua`) est déjà un cube physique avec la texture du bloc d'origine, qui redevient un bloc Minecraft au repos.
- `requestDetach` (`garrycraft_world.lua`) sait déjà détacher un bloc du monde.
- Les explosions passent déjà par EventLink (Java) et `garrycraft_events.lua`.

Pistes : sur une explosion, demander à Minecraft la liste des blocs détruits, créer un `garrycraft_block` par bloc avec une impulsion depuis le centre de l'explosion, limiter le nombre de cubes actifs (performances), et décider s'ils redeviennent des blocs au repos ou s'ils disparaissent.

Autres idées classées par l'utilisateur et Claude : arracher des bâtiments entiers au Physgun, multijoueur en coop, guerres de mobs (Combine contre mobs Minecraft, ragdolls), pont Wiremod ↔ redstone, flottaison dans l'eau, lanceur tout-en-un.
