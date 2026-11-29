# GarryCraft

**Garry's Mod, rendu et joué dans Minecraft.**

GarryCraft fusionne deux jeux qui tournent en même temps sur le même PC : **Minecraft 26.3** (avec Fabric) fournit le monde (terrain, blocs, mobs, joueur, lumière) et **Garry's Mod** fournit la physique, les objets, le Physgun, le Tool Gun, les armes, les PNJ et les addons du Workshop. Les deux images sont fusionnées pixel par pixel : un baril de GMod roule sur les blocs, se cache derrière une barrière Minecraft, et un PNJ de GMod se fait éclairer par une torche.

Le projet s'inspire d'[EldenCraft](https://github.com/SocketByte/EldenCraft), qui fait la même chose avec Elden Ring.

> Projet expérimental, pour Windows 10/11 uniquement. Il faut posséder Minecraft Java Edition et Garry's Mod (Steam).

## Sommaire

- [Fonctionnalités](#fonctionnalités)
- [Comment ça marche](#comment-ça-marche)
- [Prérequis](#prérequis)
- [Installation](#installation)
- [Lancer le jeu](#lancer-le-jeu)
- [Commandes en jeu](#commandes-en-jeu)
- [Structure du dépôt](#structure-du-dépôt)
- [Compiler soi-même](#compiler-soi-même)
- [Dépannage](#dépannage)
- [Limites connues](#limites-connues)
- [Technologies](#technologies)
- [Licence et remerciements](#licence-et-remerciements)

## Fonctionnalités

- **Une seule image** : le compositeur (add-on ReShade dans GMod) affiche l'image de Minecraft derrière la scène de GMod, avec la vraie profondeur de Minecraft. Les objets de GMod sont cachés derrière les blocs pixel par pixel, même derrière une barrière ou des feuilles.
- **Le terrain Minecraft devient physique dans GMod** : les objets tombent, roulent et rebondissent sur les blocs (y compris dalles, escaliers, barrières), jusqu'à 160 blocs autour du joueur.
- **Toutes les armes de GMod** (mode armes, touche X) : Physgun, Tool Gun, Gravity Gun, armes de Half-Life 2 et des addons, pilotées depuis Minecraft, avec le menu Q de GMod.
- **Les deux mondes agissent l'un sur l'autre** : explosions qui cassent les blocs, mobs Minecraft touchés par les armes GMod, PNJ GMod qui marchent sur le terrain (navmesh généré), redstone, portes, leviers.
- **Vie synchronisée** : dégâts cohérents entre les deux jeux, mort et réapparition dans GMod, mode créatif = invisible et invulnérable pour les PNJ.
- **Lumière partagée** : les objets GMod prennent la lumière de Minecraft (jour, nuit, torches) ; les lampes, le feu et la lampe torche de GMod éclairent Minecraft.
- **Véhicules GMod** : Minecraft suit le véhicule, caméra comprise.
- **Mode corps GMod** : les armes qui pilotent tout le corps (Metal Gear Solid V : ramper, escalader, plonger, caméra à l'épaule) font marcher le joueur GMod, et Minecraft le suit, avec une interpolation fluide.
- **Compatibilité avec le Workshop** : pour les addons, le terrain Minecraft est « le monde » (traces, impacts, portails, décalques).
- **Vue à la troisième personne** (F5) : c'est le vrai personnage GMod qui est dessiné, animé selon les mouvements du joueur Minecraft.

## Comment ça marche

```
┌──────────────────────────┐   mémoire partagée « Local\GarryCraftLink1 »   ┌──────────────────────────┐
│ Minecraft 26.3 + Fabric  │ ── pose caméra, touches, terrain, mobs, ──────▶ │ Garry's Mod              │
│ (mod Java, mixins)       │    lumière, événements, vie                     │ (addon Lua + module C++) │
│                          │ ◀── objets, véhicules, explosions, lumières ── │                          │
│                          │                                                 │                          │
│ image + profondeur ──────┼── mémoire partagée « Local\GarryCraftFrame3 » ─▶│ compositeur ReShade      │
└──────────────────────────┘                                                 │ (add-on D3D9, C++)       │
                                                                             └──────────────────────────┘
```

1. **Le mod Minecraft** (`minecraft/`) publie à chaque image la pose de la caméra, les touches, les blocs autour du joueur, les mobs, la lumière et les événements. Il copie aussi l'image et la profondeur de Minecraft.
2. **Le module GMod** (`gmodmodule/`) donne à l'addon Lua l'accès à la mémoire partagée.
3. **L'addon GMod** (`gmod/garrycraft/`) place la caméra de GMod exactement sur celle de Minecraft, construit le terrain physique, synchronise armes, vie, lumière, mobs, véhicules, et efface le fond de GMod avec une couleur clé.
4. **Le compositeur** (`compositor/`, add-on ReShade pour Direct3D 9) remplace cette couleur clé par l'image de Minecraft et écrit sa profondeur dans le tampon de profondeur de GMod.
5. **La fenêtre de GMod** est posée pile sur celle de Minecraft ; Minecraft garde le clavier et la souris.

L'historique détaillé de chaque étape de développement est dans [docs/HISTORIQUE.md](docs/HISTORIQUE.md).

## Prérequis

| Élément | Version |
|---|---|
| Windows | 10 ou 11, 64 bits |
| Minecraft Java Edition | 26.3 (compte Microsoft) |
| Garry's Mod | Steam, branche 64 bits (x86-64) obligatoire |
| Connexion Internet | pour la première installation (Java, Prism Launcher, ReShade, Minecraft) |

Java 25, Prism Launcher et ReShade sont téléchargés automatiquement par l'installeur (versions et empreintes SHA-256 vérifiées), dans `%LOCALAPPDATA%\GarryCraft`. Rien d'autre n'est installé dans Windows.

## Installation

1. Télécharge le projet (bouton **Code → Download ZIP** sur GitHub) et décompresse-le, par exemple dans `Téléchargements\garrycraft`.
2. Ferme Minecraft, Prism Launcher et Garry's Mod.
3. Double-clique sur **`Installer GarryCraft.cmd`**. L'installeur :
   - trouve Garry's Mod (Steam) ;
   - installe Java 25 et Prism Launcher dans `%LOCALAPPDATA%\GarryCraft` ;
   - compile le mod Minecraft (quelques minutes la première fois) ;
   - crée l'instance Minecraft **« GarryCraft »** (Fabric, 1920x1080) ;
   - installe l'addon, le module et le compositeur dans Garry's Mod.
4. Dans Prism Launcher, connecte ton compte Microsoft la première fois.
5. Dans Garry's Mod, **Options → Vidéo** : résolution **1920x1080** (la même que Minecraft), mode **Fenêtré**, anticrénelage **Aucun**.

Après chaque mise à jour du projet, relance simplement `Installer GarryCraft.cmd`.

## Lancer le jeu

- **`Lancer GarryCraft.cmd`** lance l'instance Minecraft puis Garry's Mod sur `gm_flatgrass`, et crée un raccourci « GarryCraft » sur le Bureau.
- **`Ouvrir Prism Launcher.cmd`** ouvre Prism Launcher et crée un raccourci sur le Bureau.
- **`Lancer Minecraft.cmd`** lance seulement l'instance Minecraft.

Entre ensuite dans un monde Minecraft et clique dans sa fenêtre : la fenêtre de GMod se pose dessus toute seule.

## Commandes en jeu

| Touche (dans Minecraft) | Action |
|---|---|
| **X** | Mode armes GMod (marche / arrêt) |
| **Clic gauche / droit** | Tirer / viser (mode armes) ; clic droit sur une porte, un levier : l'ouvrir |
| **Molette, 1 à 6** | Choisir une arme GMod |
| **Q** (maintenir) | Menu de spawn de GMod |
| **F** | Lampe torche de GMod (mode armes) ; changer d'épaule avec MGSV |
| **E / V** | « Utiliser » de GMod (véhicules, boutons) quand on vise un objet GMod |
| **G / H** | Faire tomber un objet GMod / tout nettoyer |
| **Ctrl** | Courir (en mode armes, il n'y a pas de faim) |
| **F5** | Vue à la troisième personne avec le personnage GMod |

## Structure du dépôt

```
garrycraft/
├── Installer GarryCraft.cmd      installation automatique (lance scripts/installer.ps1)
├── Lancer GarryCraft.cmd         lance Minecraft + Garry's Mod
├── Lancer Minecraft.cmd          lance seulement Minecraft
├── Ouvrir Prism Launcher.cmd     ouvre Prism Launcher
├── Diagnostic GarryCraft.cmd     rassemble les journaux dans un fichier sur le Bureau
├── minecraft/                    mod Fabric (Java 25, Gradle, mixins)
│   └── src/main/java/dev/garrycraft/
├── gmod/garrycraft/              addon Garry's Mod (Lua)
│   └── lua/{autorun,entities}/
├── gmodmodule/                   module Lua binaire de GMod (C++), DLL précompilées incluses
├── compositor/                   add-on ReShade (C++, Direct3D 9), binaire précompilé inclus
├── scripts/                      installeur et diagnostic (PowerShell)
└── docs/HISTORIQUE.md            journal des étapes de développement
```

Les binaires Windows précompilés (`compositor/GarryCraft.addon64`, `gmodmodule/gm*_garrycraft_win64.dll`) sont versionnés pour que l'installation ne demande aucun compilateur C++.

## Compiler soi-même

**Mod Minecraft** (Windows, Java 25) :

```bat
cd minecraft
gradlew.bat build
```

Le mod est produit dans `minecraft\build\libs\`.

**Compositeur et module GMod** (Linux, clang + lld + mingw, sans libc) :

```sh
cd compositor && ./build.sh     # → compositor/build/GarryCraft.addon64
cd gmodmodule && ./build.sh     # → gmodmodule/build/gm{cl,sv}_garrycraft_win64.dll
```

Copie ensuite les fichiers produits à la place des binaires précompilés.

## Dépannage

- **Écran noir dans Minecraft** : la fenêtre de GMod ne couvre pas Minecraft. Vérifie que les deux sont en 1920x1080 et clique dans Minecraft.
- **Les objets GMod ne se cachent pas derrière les blocs** : le compositeur n'est pas actif. Relance l'installeur avec GMod fermé, puis regarde `GarrysMod\bin\win64\ReShade.log` (lignes `GarryCraft :`).
- **Un problème à signaler** : lance `Diagnostic GarryCraft.cmd`, qui rassemble les journaux utiles sur le Bureau.

Journaux utiles :

- Minecraft : `%LOCALAPPDATA%\GarryCraft\prism\instances\GarryCraft\.minecraft\logs\latest.log` (lignes `[GarryCraft]`)
- Garry's Mod : `garrysmod\console.log` et `garrysmod\data\garrycraft\journal.txt`
- Compositeur : `GarrysMod\bin\win64\ReShade.log`

## Limites connues

- Windows uniquement (fenêtres Win32, Direct3D 9, mémoire partagée Windows).
- Les deux fenêtres doivent avoir la même taille (1920x1080 au plus).
- Les touches lues directement au clavier par certains addons (menus de MGSV, par exemple) ne passent pas, car c'est Minecraft qui a le clavier.
- À travers un portail GMod, on voit la map de GMod, pas Minecraft.
- Certains addons du Workshop dépendent de bases ou de contenus à installer à part (TFA Base, contenu Portal…).

## Technologies

- **Java 25**, Fabric Loader 0.19.5, Fabric Loom, Mixin, API Foreign Function & Memory (appels Win32 sans JNI)
- **Lua** (GLua de Garry's Mod)
- **C++** sans bibliothèque standard, compilé avec clang pour Windows x64 : module Lua de GMod, add-on ReShade 6.x (Direct3D 9, shaders HLSL compilés à l'exécution avec `d3dcompiler_47`)
- **PowerShell** et scripts `.cmd` pour l'installation
- Prism Launcher, ReShade 6.8.0

## Licence et remerciements

GarryCraft est distribué sous licence [MIT](LICENSE).

- Inspiré d'[EldenCraft](https://github.com/SocketByte/EldenCraft) (MIT, SocketByte) : mêmes versions de Minecraft, Fabric et Loom.
- Le wrapper Gradle vient du projet Gradle (Apache 2.0).
- Minecraft est une marque de Mojang/Microsoft, Garry's Mod de Facepunch Studios. GarryCraft n'est affilié à aucun des deux et ne contient aucun de leurs fichiers.
