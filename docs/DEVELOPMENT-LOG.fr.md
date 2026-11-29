# GarryCraft development log (French)

> This is the original step-by-step development log, written in French while the project was built. For installation and usage in English, see the [README](../README.md).

Journal des étapes, dans l'ordre où elles ont été construites.

## Étape 1 : la caméra

But : quand tu bouges dans Minecraft, la caméra de Garry's Mod bouge pareil.
Les deux jeux sont encore dans deux fenêtres séparées ; la fusion des images, c'est l'étape 2.

```
Minecraft (mod Fabric)  --pose.txt-->  Garry's Mod (addon Lua)
position, angles, champ de vision      CalcView : la caméra suit
```

## Étape 2 : un seul écran

Garry's Mod efface sa map et son ciel en magenta. Le mod Minecraft pose la fenêtre de GMod
pile sur Minecraft, rend le magenta transparent et laisse passer les clics : on ne voit plus que
les objets de GMod, par-dessus le monde Minecraft.

**Mise à jour :** ferme Minecraft, Prism et Garry's Mod, puis relance « Installer GarryCraft.cmd ».

**Réglages de Garry's Mod** (Options → Vidéo) :
- Mode d'affichage : **Fenêtré sans bordure** (ou « Fenêtré »)
- Résolution : **1280 x 720**, la même que la fenêtre de Minecraft
- Anticrénelage : **Aucun** (sinon un liseré rose apparaît autour des objets)

**Jouer :**
1. Lance Garry's Mod sur **gm_flatgrass**.
2. Lance l'instance GarryCraft et entre dans un monde **superplat**.
3. Clique dans Minecraft : la fenêtre de GMod se colle dessus toute seule.
4. **G** fait tomber un objet GMod (baril, pastèque, canapé…) devant toi, **H** nettoie tout.

**Limites de cette étape :**
- Les objets tombent sur le sol de gm_flatgrass, pas encore sur les blocs Minecraft (étape 3).
- Ils restent visibles à travers les murs Minecraft (corrigé à l'étape 3, avec le terrain).
- Si Minecraft plante, GMod peut rester transparent aux clics : ferme-le et relance-le.

## Étape 3 : le terrain Minecraft dans GMod

Le mod Minecraft envoie les blocs solides autour du joueur (33 x 21 x 33 blocs) dans
`garrysmod/data/garrycraft/terrain.txt`, dès qu'ils changent. Garry's Mod en fait :
- une **surface physique invisible** : les objets tombent sur les blocs, dans les trous,
  rebondissent sur les murs ;
- un **masque de profondeur** : les objets cachés derrière un bloc ne sont plus dessinés.

Le monde Minecraft est placé en l'air, 60 blocs au-dessus du sol de gm_flatgrass, qui ne gêne
plus. Le joueur GMod suit la caméra en noclip. Plus besoin de s'aligner sur le sol de la map.

**Limites :** les blocs non pleins (dalles, escaliers, barrières) comptent comme des cubes
entiers ; au-delà de 16 blocs autour de toi, les objets n'ont plus de sol et tombent.

## Étape 4 : toutes les armes de GMod

Les vraies armes de GMod (Physgun, Tool Gun, Gravity Gun, armes de Half-Life 2...), pilotées depuis
Minecraft, avec leurs effets d'origine (rayons, flammes, explosions, écran du Tool Gun).

Dans Minecraft :
- Les armes de GMod sont en main dès le départ. **X** : revenir à la main Minecraft (casser /
  poser des blocs), puis X à nouveau pour reprendre les armes.
- **Clic gauche** : tir principal (Physgun : attraper ; Tool Gun : utiliser l'outil).
- **Clic droit** : tir secondaire (Physgun : figer l'objet tenu).
- **R** : recharger (Physgun : libérer les objets figés visés).
- **Molette** : arme suivante / précédente dans le vrai sélecteur de GMod ; **clic gauche** pour
  confirmer. En tenant un objet au Physgun : le rapprocher / éloigner.
- **Touches 1 à 6** : emplacements d'armes, comme dans GMod.
- L'outil du Tool Gun se choisit dans le menu de spawn (onglet Outils).

En mode armes, Minecraft ne casse ni ne pose de blocs, et ne change pas d'objet en main.

## Étape 5 : le menu de spawn (menu Q)

- **Maintenir A (clavier AZERTY) / Q (clavier QWERTY)** dans Minecraft : le vrai menu de spawn de
  GMod s'ouvre par-dessus Minecraft. Clique sur un objet, un ragdoll, un PNJ ou un véhicule : il
  apparaît là où tu regardes, sur les blocs Minecraft.
- **Relâcher la touche** : le menu se ferme, Minecraft reprend la main.
- Cette touche ne jette plus l'objet en main dans Minecraft. H nettoie aussi ce qui vient du menu.

## Étape 7 : le compositeur (vraie transparence)

Avant, la fenêtre de GMod rendait une couleur « transparente » ; tout ce qui était à moitié
transparent (fumée, lueurs) devenait noir. Maintenant :

1. Minecraft copie chaque image (le monde seul, puis la main et le HUD) dans une mémoire partagée.
2. Dans GMod, le **compositeur GarryCraft** (un add-on ReShade, `compositor/`) remplace le fond de
   GMod par le monde Minecraft. GMod dessine ses objets, armes et effets directement par-dessus :
   la transparence est exacte. Le HUD de Minecraft est posé par-dessus tout, juste avant l'affichage.

L'installateur met ReShade (6.8.0, version add-ons) dans `GarrysMod\bin\win64\d3d9.dll`, avec
`ReShade.ini` et `garrycraft-addons\GarryCraft.addon64`. **Solo uniquement** : ne va pas sur des
serveurs en ligne avec ReShade et ses add-ons.

**Désinstaller le compositeur :** supprime `d3d9.dll`, `ReShade.ini` et le dossier
`garrycraft-addons` dans `GarrysMod\bin\win64` (et remets `d3d9.dll.avant-garrycraft` s'il existe).

Le compositeur se compile depuis Linux sans Visual Studio : `compositor/build.sh` (voir l'en-tête).

## Installation

### 1. Installer Java 25 (pour compiler le mod)
Télécharge **Eclipse Temurin JDK 25** (Windows x64, fichier `.msi`) sur https://adoptium.net
et installe-le en cochant « Set JAVA_HOME ».

### 2. Compiler le mod Minecraft
Ouvre un terminal dans le dossier `minecraft` et lance :
```
gradlew.bat build
```
La première fois, ça télécharge Minecraft et Fabric (quelques minutes).
Le mod se trouve ensuite dans `minecraft\build\libs\garrycraft-0.1.0.jar`.

### 3. Préparer Minecraft
Dans **Prism Launcher** : crée une instance **Minecraft 26.3**, avec le chargeur **Fabric**.
Mets `garrycraft-0.1.0.jar` dans le dossier `mods` de l'instance
(clic droit sur l'instance → Dossier → mods).

### 4. Installer l'addon Garry's Mod
Copie le dossier `gmod\garrycraft` dans
`C:\Program Files (x86)\Steam\steamapps\common\GarrysMod\garrysmod\addons\`.

Si Garry's Mod est installé ailleurs : lance Minecraft une fois, ferme-le, puis ouvre
`config\garrycraft.properties` dans le dossier de l'instance et corrige `gmod_data`
(chemin vers `garrysmod\data`). Attention : dans ce fichier, chaque `\` s'écrit `\\`.

## Tester

1. Lance **Garry's Mod**, partie solo sur **gm_flatgrass**.
2. Ouvre la console (touche `²` ou `~`, à activer dans les options si besoin) et tape :
   ```
   engine_no_focus_sleep 0
   garrycraft_debug 1
   ```
   La première commande empêche GMod de ralentir quand sa fenêtre n'est pas active.
3. Lance **Minecraft**, crée un monde **superplat**, et appuie sur `F3 + P` pour qu'il ne se
   mette pas en pause quand tu cliques ailleurs.
4. Mets les deux fenêtres côte à côte, joue dans Minecraft.

**Ce qui doit se passer :** en haut à gauche de GMod, la position Minecraft s'affiche, et la caméra
de GMod suit tes déplacements, tes sauts et ton regard.

La commande `garrycraft_recentrer` (console GMod) fait correspondre ta position Minecraft actuelle
avec la position de ton joueur GMod.

## Me faire un retour
- Est-ce que la caméra suit ? Dans le bon sens (tourner à gauche dans Minecraft = à gauche dans GMod) ?
- Est-ce que ça saccade ou ça a du retard ?
- En cas de souci : le fichier `logs\latest.log` de l'instance Minecraft (lignes `[GarryCraft]`)
  et ce qu'affiche la console GMod.

## Licence
MIT. Inspiré d'EldenCraft (MIT, SocketByte) : mêmes versions de Minecraft, Fabric et Loom,
et même façon de lire la caméra en 26.3. Le wrapper Gradle vient du projet Gradle (Apache 2.0).

## Étape 8 : la lumière de Minecraft dans GMod

Minecraft envoie la lumière de chaque bloc autour du joueur (ciel, torches, heure du jour) dans `garrysmod/data/garrycraft/light.txt`. Les objets, PNJ et l'arme en main de GMod sont éclairés comme les blocs autour d'eux : sombres la nuit et sous terre, orangés près d'une torche. Commande console pour couper : `garrycraft_lumiere 0`.

## Étape 9 : GMod et Minecraft agissent l'un sur l'autre

- **Explosions GMod → Minecraft** : grenades, roquettes, barils explosifs, SLAM, dynamite du Tool Gun déclenchent une vraie explosion Minecraft (blocs détruits, mobs blessés).
- **Tirs GMod → Minecraft** : chaque balle (joueur et PNJ de GMod) touche les mobs Minecraft, les blesse et les repousse, et casse le verre, les feuilles et les plantes qu'elle traverse. Le pied-de-biche et la matraque frappent aussi.
- **TNT et creepers → GMod** : leur souffle projette et casse les objets GMod et blesse ses PNJ (les barils explosifs touchés explosent à leur tour… dans Minecraft aussi).
- Fonctionne en partie solo (le mod passe par le serveur intégré). Fichiers : `events.txt` (GMod → Minecraft) et `mc_events.txt` (Minecraft → GMod).

## Étape 10 : mobs, objets solides et véhicules

- **Mobs Minecraft dans GMod** : chaque mob proche a une boîte invisible dans GMod (NextBot `garrycraft_mob`). Les objets lancés au Physgun et les véhicules qui le percutent blessent le vrai mob ; les PNJ hostiles de GMod attaquent tous les mobs, les PNJ amis (rebelles, Alyx…) attaquent les monstres.
- **Objets GMod solides dans Minecraft** : les objets au repos (et ceux gelés au Physgun) remplissent les blocs qu'ils occupent de barrières invisibles : on marche dessus, on s'abrite derrière. Elles disparaissent quand l'objet bouge ; celles d'une partie fermée en cours sont retirées au lancement suivant.
- **Véhicules** : fais apparaître une Jeep ou un hydroglisseur (menu Q > Véhicules), vise-la de près et appuie sur **E** pour monter (E ouvre l'inventaire seulement quand tu ne vises rien d'utilisable de GMod). **ZQSD** pour conduire, **espace** = frein à main, **Maj** = turbo, **E** pour descendre. (V fait la même chose que E.) Le joueur Minecraft suit le siège.

## Étape 11 : encore plus d'échanges entre les deux jeux

- **E = « utiliser » de GMod** quand tu vises de près un véhicule, un bouton, un objet ou un PNJ (monter dans la Jeep, porter un objet, faire suivre un rebelle). Sinon E ouvre l'inventaire comme d'habitude.
- **Main Minecraft (mode armes coupé avec X)** : la pioche, la hache, la pelle ou la main cassent les objets GMod (les caisses se brisent, les objets incassables se « minent » comme des blocs, plus vite avec un meilleur outil) ; l'épée et la hache frappent les PNJ de GMod.
- **Projectiles Minecraft** : les flèches (des squelettes aussi), tridents, boules de feu… touchent les objets et PNJ de GMod ; les boules de feu les enflamment.
- **Eau, lave, feu de Minecraft** : les objets GMod flottent dans l'eau (le bois mieux que le métal) et s'y éteignent ; la lave et le feu enflamment objets et PNJ.
- **Coups reçus dans GMod** (zombie, matraque, feu, accident en Jeep) : ton joueur Minecraft perd de la vie.
- Les PNJ restés suspendus quand le bloc sous leurs pieds disparaît retombent.

## Étape 12 : finitions

- **Synchronisation exacte** : chaque image de Minecraft porte le numéro de sa pose de caméra (`pose_frame.txt`) ; GMod dessine avec cette pose et l'indique au compositeur (`render_seq.txt`), qui affiche l'image Minecraft correspondante (mémoire partagée v2, deux emplacements). Les objets et PNJ restent collés au monde, même en tournant vite.
- **Physgun et Gravity Gun sur les mobs Minecraft** : Physgun = clic gauche maintenu pour tenir le mob, relâcher pour le lâcher avec l'élan ; Gravity Gun = clic droit pour attraper/lâcher, clic gauche pour projeter.
- **HUD** : en mode armes (X), l'interface de Minecraft est masquée et GMod affiche viseur, vie (celle du joueur Minecraft) et munitions ; elle revient en mode Minecraft.
- **Casse à la Minecraft** : les objets GMod se fissurent avec les textures de fissures de Minecraft pendant qu'on les mine, puis éclatent avec les particules et le bruit de casse de Minecraft.

## Étape 14 : PNJ et monstres, nage, feu

- **Gravity Gun et Physgun sur les mobs** : la visée se fait côté serveur GMod (là où les boîtes des mobs existent).
- **Les monstres de Minecraft attaquent les PNJ de GMod** : chaque PNJ a un double invisible dans Minecraft (golem de fer sans intelligence, étiquette `garrycraft_double`) que zombies, squelettes et araignées prennent pour cible ; leurs coups reviennent au PNJ (`npcs.txt`, événement `N`).
- **Les PNJ nagent** : dans l'eau Minecraft, ils remontent et flottent à la surface.
- **Le feu se propage** : un objet ou un PNJ de GMod en feu allume les blocs Minecraft autour de lui (événement `F`), et le feu s'étend ensuite tout seul.

## Étape 20 : sauvegarde, blocs, Tool Gun, redstone

- **Sauvegarde des constructions** : objets, véhicules, entités du Tool Gun, leurs liaisons et les PNJ sont enregistrés pour chaque monde Minecraft (`garrysmod/data/garrycraft/saves/`), toutes les 15 secondes, en changeant de monde et en fermant GMod, puis remis exactement au même endroit à la partie suivante (`world.txt` donne le nom du monde).
- **Blocs Minecraft attrapables** : au Physgun (clic gauche maintenu) ou au Gravity Gun (clic droit pour attraper, clic gauche pour projeter), le bloc visé se détache et devient un cube physique GMod avec sa texture. Il redevient un bloc Minecraft après 2 secondes au repos (sauf s'il est gelé au Physgun) ; cassé à la pioche, il tombe en objet à ramasser.
- **Tool Gun sur les blocs** : cordes, soudures, propulseurs, roues… s'accrochent aux blocs Minecraft. Si le bloc d'ancrage est cassé, la liaison lâche.
- **Redstone** : une lampe, lumière, propulseur ou émetteur GMod collé à un levier, un bouton, une torche ou de la poudre de redstone s'allume avec le courant ; la dynamite explose. Un bouton GMod enfoncé place un bloc de redstone dans sa case et alimente les circuits autour.

## Étape 23 : entités, personnage, inventaire

- **Physgun et Gravity Gun sur toutes les entités Minecraft** : objets au sol, wagonnets, bateaux, TNT allumée, blocs qui tombent, cristaux de l'End, flèches plantées. Ces « objets » ne sont ni attaqués par les PNJ ni blessés par les chocs.
- **Personnage GMod en troisième personne** (F5) : ton modèle de joueur GMod remplace Steve (rendu invisible), animé (immobile, marche, course, accroupi) selon l'arme en main, la tête suivant le regard, l'arme dans les mains, éclairé par Minecraft. Pose GC9 (position et orientation du corps, vitesse, accroupi).
- **Objets GMod dans l'inventaire** (main Minecraft, X) : clic droit sur un objet GMod = un papier « GMod : nom » dans l'inventaire (un bloc détaché redevient l'objet du bloc) ; clic droit avec ce papier = l'objet est reposé là où tu vises, avec le geste de Minecraft.

## Étape 27 : canal direct en mémoire partagée

Les deux jeux ne passent plus par les fichiers texte de `garrysmod/data/garrycraft` : tout passe
par la mémoire partagée `Local\GarryCraftLink1` (16 emplacements de 1 Mio, un par ancien fichier,
protégés par un numéro de séquence).

- GMod : module binaire `gmodmodule/gmcl_garrycraft_win64.dll` (+ `gmsv_`), installé dans
  `garrysmod/lua/bin`. Il appelle l'API Lua exportée par `lua_shared.dll` ; compilé par
  `gmodmodule/build.sh`. Lua : `GC.ReadData`, `GC.WriteData`, `GC.AppendData`.
- Minecraft : `ShmLink.java`.
- Le compositeur lit `render_seq` dans la même mémoire (plus d'écriture de fichier à chaque image).
- Secours : sans module, ou si l'autre jeu ne bat plus depuis 1,5 s, les fichiers sont utilisés
  comme avant. Les gros instantanés (terrain, lumière, mobs) ne sont réécrits sur disque que
  toutes les 2 s quand GMod lit la mémoire.
- Journal de la console de GMod : `garrysmod/console.log` (`con_logfile` dans autoexec.cfg).

## Étape 28 : échanges à chaque image

Avec le canal mémoire actif, les rythmes ne sont plus bridés : mobs (positions interpolées comme à
l'écran, jusqu'à 240 fois par seconde), ordres de GMod lus par Minecraft à chaque image,
événements de Minecraft et mobs tenus au Physgun traités à chaque tick de GMod (`GC.Throttle`).
Sans canal, les anciens rythmes (20 ou 10 fois par seconde) reviennent.

## Étape 29 : terrain lointain et code source de Minecraft

- Zone détaillée agrandie : 32 blocs autour du joueur (avant 24), 12 au-dessus et en dessous.
- Terrain lointain jusqu'à 160 blocs (`FarTerrainLink.java`, `terrain_far.txt`, emplacement 15) :
  hauteur du sol de chaque colonne, lue dans la carte des hauteurs de Minecraft quelques rangées par
  image. GMod en fait des boîtes de collision par morceaux de 16 x 16 colonnes (12 par tick) et
  une surface de profondeur (objets cachés derrière les collines). Les objets n'y gèlent plus.
- D'après le code source de Minecraft 26.3 : la barre cachée en mode armes passe par `Gui.hud`
  (l'ancien réglage `hideGui` n'existe plus), les mobs lancés partent tout de suite
  (`needsSync`/`syncVelocity`, l'ancien `hurtMarked` n'existe plus), dégâts et orientation du
  corps sans réflexion.

## Étape 30 : plus de hauteur, sauvegarde retirée

- Zone détaillée : 24 blocs au-dessus et en dessous de la caméra (avant 12), lue quelques couches
  par image ; côté GMod, maillage de profondeur par morceaux de 8 x 8 colonnes (seuls ceux qui
  changent sont refaits).
- La sauvegarde automatique par monde (étape 20) est retirée : `garrycraft_save.lua` est vide.

## Étape 31 : compatibilité avec les addons du Workshop

- Pour les addons, le terrain Minecraft EST le monde : toutes les traces Lua (`util.TraceLine`,
  `util.TraceHull`, donc `ply:GetEyeTrace`) le rapportent avec `HitWorld`, et les traces « monde
  seulement » (masques *BRUSHONLY*) le trouvent aussi (serveur). GarryCraft utilise
  `GC.RawTraceLine/Hull`.
- Navmesh (`garrycraft_nav.lua`) : les surfaces praticables du terrain détaillé deviennent des
  zones de navigation reliées entre elles ; les PNJ nextbot des addons y trouvent leur chemin.

## Étape 32 : mêlée, visée, mort dans GMod, effets, performances

- Mêlée : toute arme dont le coup touche la boîte d'un mob dans GMod blesse le mob Minecraft.
- Visée : clic droit maintenu transmis (bit 20 des touches) ; le HUD des armes et des addons
  (lunettes, viseurs) reste affiché en mode armes.
- Mode armes : le joueur vit et meurt dans GMod (`GmodHealth.java` + `ServerPlayerMixin` : les
  dégâts du joueur Minecraft partent vers GMod, « PD »), réapparition au bout de 3 s.
- Effets des addons : côté client, les traces voient les blocs (rayon dans la grille de blocs) ;
  avec le compositeur, les effets plein écran (RenderScreenspaceEffects) s'appliquent à toute
  l'image.
- Performances : maillages de profondeur dessinés une fois ($nocull), morceaux alignés sur le
  monde (rien à refaire en glissant), navmesh au plus toutes les 10 s, terrain lointain stable.

## Étape 33 : vie synchronisée

Une seule vie pour les deux jeux (20 points Minecraft = 100 dans GMod), dans les deux modes :
`HealthSync.java` envoie « HP » quand la vie Minecraft change, GMod envoie « HS » quand la sienne
change ; chaque côté ignore la valeur qu'il vient de recevoir. La mort GMod ne tue pas le joueur
Minecraft (un demi-cœur minimum) ; vie GMod plafonnée à 100 en mode armes.

## Étape 34 : masquage plus juste, portes au clic gauche

- Terrain : '1' = cube plein et opaque (collision + masquage), '5' = solide partiel ou transparent
  (barrière, dalle, escalier, porte, vitre, feuilles...) : collision seulement, ne cache plus les
  objets et PNJ de GMod derrière lui.
- Mode armes : clic gauche sur une porte, une trappe, un portillon, un bouton ou un levier de
  Minecraft = l'ouvrir / l'actionner (pas de tir à ce moment-là).

## Étape 35 : vraie forme des blocs partiels, portes au clic droit

- Blocs partiels qui cachent (barrières, dalles, escaliers, portes, trappes, feuilles...) : leur
  forme (boîtes en seizièmes de bloc) suit les cases dans terrain.txt ; GMod cache ses objets et
  PNJ derrière cette forme exacte. Vitres, glace, barreaux : ne cachent rien.
- Mode armes : c'est le clic DROIT sur une porte / trappe / portillon / bouton / levier qui
  l'actionne (pas de tir secondaire ni de visée à ce moment-là).

## Étape 37 : profondeur de Minecraft pixel par pixel

Le masquage des objets GMod ne repose plus sur une copie approximative des blocs : Minecraft envoie
sa vraie profondeur (troisième plan de `Local\GarryCraftFrame3`, float 32 bits, avec ses plans
proche et lointain). Le compositeur, quand GMod efface sa profondeur juste après la couleur clé,
la remplit avec celle de Minecraft convertie dans la projection de GMod (znear 2, zfar 30000), par
un pixel shader ps_2_0 assemblé à la main. Barrières, feuilles, mobs, tout cache exactement.
Le module GMod (`DepthActive`) le signale : les maillages de profondeur par blocs ne sont plus
dessinés. Si la carte graphique refuse le shader, l'ancien masquage reprend tout seul.

## Étape 38 : profondeur réussie

Minecraft 26.3 utilise une profondeur inversée (1 = proche, 0 = ciel) ; le shader du compositeur
est compilé à l'exécution par d3dcompiler_47.dll. L'arme et les mains de GMod effacent la
profondeur avant d'être dessinées (jamais cachées par le décor). Masquage exact vérifié.

## Étape 39 : dégâts cohérents, créatif, blocs non attrapables

- Mode armes : Minecraft calcule ses coups (armure, difficulté, délai entre deux coups) et la vie
  suit dans GMod (« HP ») ; un coup mortel sauve le joueur Minecraft (comme un totem, sans effet)
  et tue le joueur GMod (« KD », `LivingEntityMixin`). Les tirs et explosions de GMod rejoués dans
  Minecraft ne touchent plus le joueur Minecraft (déjà comptés dans GMod).
- Créatif / spectateur dans Minecraft (« GM ») : joueur GMod invulnérable et invisible pour les PNJ.
- Les blocs de Minecraft ne s'attrapent plus au Physgun / Gravity Gun (`GC.GrabBlocks = false`).

## Étape 40 : lumières

- GMod : lumière de Minecraft lissée (moyenne des 8 cases voisines, sans les blocs pleins),
  par face (le côté tourné vers une torche est éclairé, l'autre sombre), lever et coucher du
  soleil orangés, torches qui vacillent légèrement.
- GMod -> Minecraft (`GlowLink.java`, événement « LS ») : lampes et lumières du Tool Gun, lampe
  torche, objets et PNJ en feu, feux, lumières dynamiques des addons, éclairs d'explosion posent
  des blocs de lumière invisibles (minecraft:light) dans l'air ; retirés quand la lumière bouge,
  et tous si GMod ne donne plus de nouvelles depuis 3 s.

## Étape 41 : lampe torche, véhicules

- F en mode armes = lampe torche de GMod (impulsion 100), plus d'échange de main dans Minecraft.
- Véhicule pris en main : jamais gelé ; diagnostic au journal pendant la conduite (gel, vitesse,
  sol sous chaque objet physique).

## Étape 42 : véhicules enfoncés

Diagnostic : à chaque reconstruction d'un morceau de terrain sous un véhicule (recentrage de la
zone), la nouvelle collision naissait collée aux roues et le véhicule s'y enfonçait (roues
enterrées, bloqué). Désormais : objets posés soulevés de quelques unités à chaque reconstruction,
véhicule enfoncé remis sur le sol quand on monte dedans, recentrage vertical seulement après
10 blocs (moins de reconstructions).

## Étape 43 : roues des véhicules

Le terrain devient un objet « gelé » (MOVETYPE_VPHYSICS, mouvement coupé) au lieu de MOVETYPE_NONE :
les roues des véhicules de GMod roulent sur les objets gelés mais traversaient le terrain.
Le terrain ne peut pas être dégelé (Physgun, Gravity Gun).

## Étape 44
- Corps à la 3e personne : position et orientation interpolées comme le rendu de Minecraft (plus de sauts 20 fois par seconde), jambes animées selon la vraie direction de marche (avant, arrière, côté) et vitesse des pas réglée sur la vitesse réelle : les pieds ne glissent plus.
- Correction de l'erreur garrycraft_body.lua:111 (des milliers de fois par partie).
- Lampe torche (F) : même faisceau que dans GMod, dessiné par le compositeur sur l'image de Minecraft avec sa vraie profondeur (plus de blocs de lumière carrés).
- Compatibilité addons : les blocs Minecraft ont une texture de « monde » (plus « **studio** ») et l'entité du terrain répond IsWorld() = vrai (pistolets à portails, projectiles, décalques).

## Étape 45
- Mode corps GMod : avec une arme d'addon qui pilote tout le corps (Metal Gear Solid V), c'est le joueur GMod qui marche avec la vraie physique de GMod sur les blocs ; Minecraft le suit (comme au volant d'un véhicule) et prend la caméra de l'addon (à l'épaule). Touches : ZQSD, espace (saut, plongeon, escalade), Maj (accroupi / ventre), Ctrl (sprint), Alt (marcher), clic droit (viser), F (changer d'épaule).
- Portails (et autres entités transparentes dessinées par leur addon) : ils n'étaient plus dessinés à cause de l'éclairage Minecraft ; ils sont laissés tels quels.
- Corps à la 3e personne : animation « en l'air » quand on saute ou tombe (plus en marchant dans le vide), et diagnostic pieds/sol dans le journal.

## Étape 46
- Mode corps GMod (MGSV) fluide : GMod envoie pieds + caméra avec l'heure de chaque image ; Minecraft les rejoue interpolés avec un petit retard (≈ une image de GMod), quelle que soit la cadence des deux jeux. Plus d'à-coups de caméra ni de mouvement.
- F et molette passent d'abord par les addons (PlayerBindPress), comme de vraies touches de GMod : changement d'épaule et d'arme de MGSV.

## Étape 47
- Performances (maps chargées, villes) : le client ne construit plus les maillages de profondeur du terrain quand le compositeur donne la vraie profondeur de Minecraft ; le serveur construit le terrain proche 3 ms par tick au plus (plus de pics de 50 ms), le terrain lointain 2 ms par tick au plus ; le navmesh n'est calculé que s'il y a des PNJ/nextbots (toutes les 15 s, 2 ms par tick).

## Étape 48
- 1920x1080 en fenêtré : l'installeur règle Minecraft en 1920x1080 ; GMod se règle à la main (Options > Vidéo : 1920x1080, fenêtré). Avec ou sans bordure, le contenu de GMod est posé pile sur celui de Minecraft (décalage de la barre de titre compensé). Correction : erreur HealthSync (mode créatif jamais envoyé à GMod). Écran noir corrigé : Minecraft ne vide son image pour GMod que si la fenêtre de GMod le couvre vraiment (devant lui, même taille).

## Étape 49
- Mode armes (X) : plus de faim (règles de GMod). La faim baissait sans qu'on puisse manger (clic droit pris par les armes, barre cachée) et empêchait de courir avec Ctrl.
