// GarryCraft - compositeur pour Garry's Mod (add-on ReShade, Direct3D 9).
//
// Le mod Minecraft copie chaque image qu'il dessine dans la mémoire partagée
// « Local\GarryCraftFrame3 » : le monde seul, sa profondeur, puis le HUD et la main.
//
// Profondeur : au moment où GMod efface le fond, on remplit aussi sa profondeur avec celle de
// Minecraft (convertie dans la projection de GMod, par un petit pixel shader). Les objets de GMod
// sont alors cachés exactement par tout ce que Minecraft dessine (barrières, feuilles, mobs...),
// pixel par pixel, au lieu d'une approximation par blocs.
//
// Dans GMod, l'addon Lua efface le fond (et la map, juste après qu'elle est dessinée) avec une
// couleur clé presque noire (1, 0, 1). Ce module intercepte ces effacements et dessine à la place
// l'image du monde Minecraft. GMod dessine ensuite ses objets, ses armes et ses effets (fumée,
// lueurs...) directement par-dessus : la carte graphique mélange les couleurs, la transparence est
// exacte. Juste avant l'affichage, le HUD de Minecraft est posé par-dessus tout le reste.
//
// Compilé sans bibliothèque C : uniquement Windows (kernel32) et les interfaces de Direct3D 9 et
// de ReShade, appelées par leurs tables de méthodes.

#include <Windows.h>
#include <d3d9.h>
#include <reshade.hpp>

extern "C" __declspec(dllexport) const char *NAME = "GarryCraft";
extern "C" __declspec(dllexport) const char *DESCRIPTION =
    "Affiche le monde Minecraft derrière Garry's Mod (crossover GarryCraft).";

namespace {

// ---- Mémoire partagée (même format que FrameLink.java côté Minecraft) ----------------------
// Deux emplacements d'image, chacun marqué du numéro de la pose de caméra avec laquelle Minecraft
// l'a dessinée. GMod écrit dans render_seq.txt le numéro de la pose qu'il utilise ; on affiche
// l'emplacement qui porte ce numéro : le monde Minecraft et les objets de GMod sont alignés.
constexpr DWORD MAGIC = 0x52464347; // "GCFR"
constexpr DWORD VERSION = 3;
constexpr SIZE_T HEADER = 4096;
constexpr UINT MAX_W = 1920, MAX_H = 1080;
constexpr SIZE_T PLANE_MAX = SIZE_T(MAX_W) * MAX_H * 4;
constexpr SIZE_T PLANE_COUNT = 3; // monde, HUD, profondeur
constexpr SIZE_T MAP_SIZE = HEADER + 2 * PLANE_COUNT * PLANE_MAX;
constexpr LONG FLAG_OVERLAY = 1;     // le plan HUD est présent
constexpr LONG FLAG_HIDE_OVERLAY = 2; // menu Q ouvert : ne pas poser le HUD Minecraft dessus
constexpr LONG FLAG_DEPTH = 4;        // le plan profondeur est présent

struct Slot {
  volatile LONG64 seq;      // +0 : impair pendant l'écriture (verrou de séquence)
  volatile LONG64 poseSeq;  // +8 : pose de caméra de cette image
  volatile LONG64 frame;    // +16
  volatile LONG width;      // +24
  volatile LONG height;     // +28
  volatile LONG flags;      // +32
  volatile float zNear;     // +36 : projection de Minecraft (blocs)
  volatile float zFar;      // +40
  volatile LONG pad[5];     // jusqu'à 64 octets
};

struct Header {
  volatile DWORD magic;     // 0
  volatile DWORD version;   // 4
  volatile LONG64 unused[4];// 8..39
  volatile LONG64 beat;     // 40 : incrémenté par ce module à chaque image (« je suis là »)
  volatile LONG64 unused2[2];// 48..63
  Slot slots[2];            // 64, 128
};
static_assert(sizeof(Slot) == 64, "Slot");

HANDLE g_map = nullptr;
BYTE *g_view = nullptr;
DWORD g_nextOpenTry = 0;

Header *header() { return reinterpret_cast<Header *>(g_view); }

bool openShared() {
  if (g_view) return true;
  DWORD now = GetTickCount();
  if (int(now - g_nextOpenTry) < 0) return false;
  g_nextOpenTry = now + 1000; // Minecraft pas encore lancé : on réessaie chaque seconde
  g_map = OpenFileMappingW(FILE_MAP_ALL_ACCESS, FALSE, L"Local\\GarryCraftFrame3");
  if (!g_map) return false;
  g_view = static_cast<BYTE *>(MapViewOfFile(g_map, FILE_MAP_ALL_ACCESS, 0, 0, MAP_SIZE));
  if (!g_view) {
    CloseHandle(g_map);
    g_map = nullptr;
    return false;
  }
  return true;
}

void closeShared() {
  if (g_view) UnmapViewOfFile(g_view);
  if (g_map) CloseHandle(g_map);
  g_view = nullptr;
  g_map = nullptr;
}

// ---- Numéro de pose utilisé par GMod (garrysmod/data/garrycraft/render_seq.txt) -------------
WCHAR g_seqPath[2][MAX_PATH + 64];
int g_seqPaths = 0;

void appendW(WCHAR *dst, const WCHAR *src) {
  while (*dst) dst++;
  while (*src) *dst++ = *src++;
  *dst = 0;
}

void initSeqPaths() {
  if (g_seqPaths) return;
  WCHAR exe[MAX_PATH];
  DWORD n = GetModuleFileNameW(nullptr, exe, MAX_PATH);
  if (n == 0 || n >= MAX_PATH) { g_seqPaths = -1; return; }
  while (n > 0 && exe[n - 1] != L'\\') n--; // dossier de l'exécutable, avec la barre finale
  exe[n] = 0;
  // gmod_win64.exe à la racine du jeu, ou ancien emplacement dans bin\win64.
  g_seqPath[0][0] = 0;
  appendW(g_seqPath[0], exe);
  appendW(g_seqPath[0], L"garrysmod\\data\\garrycraft\\render_seq.txt");
  g_seqPath[1][0] = 0;
  appendW(g_seqPath[1], exe);
  appendW(g_seqPath[1], L"..\\..\\garrysmod\\data\\garrycraft\\render_seq.txt");
  g_seqPaths = 2;
}

// render_seq dans la mémoire du module GMod (« Local\\GarryCraftLink1 », emplacement 2), écrit à
// chaque image sans passer par le disque. -1 si le module n'est pas là.
HANDLE g_linkMap = nullptr;
bool g_flashOn = false; // lampe torche de GMod allumée (écrit par GMod avec render_seq)
BYTE *g_link = nullptr;
DWORD g_nextLinkTry = 0;

LONG64 readRenderSeqLink() {
  if (!g_link) {
    DWORD now = GetTickCount();
    if (int(now - g_nextLinkTry) < 0) return -1;
    g_nextLinkTry = now + 1000;
    g_linkMap = OpenFileMappingW(FILE_MAP_ALL_ACCESS, FALSE, L"Local\\GarryCraftLink1");
    if (!g_linkMap) return -1;
    g_link = static_cast<BYTE *>(MapViewOfFile(g_linkMap, FILE_MAP_ALL_ACCESS, 0, 0, 4096 + 3 * (1 << 20)));
    if (!g_link) {
      CloseHandle(g_linkMap);
      g_linkMap = nullptr;
      return -1;
    }
  }
  if (*reinterpret_cast<const volatile DWORD *>(g_link) != 0x4B4C4347) return -1; // "GCLK"
  const BYTE *slot = g_link + 4096 + 2 * (1 << 20);
  for (int tries = 0; tries < 8; tries++) {
    LONG64 s1 = *reinterpret_cast<const volatile LONG64 *>(slot);
    if (s1 == 0) return -1;
    if (s1 & 1) continue;
    DWORD len = *reinterpret_cast<const volatile DWORD *>(slot + 8);
    LONG64 v = 0;
    bool any = false;
    for (DWORD k = 0; k < len && k < 24; k++) {
      BYTE c = *reinterpret_cast<const volatile BYTE *>(slot + 64 + k);
      if (c < '0' || c > '9') break;
      v = v * 10 + (c - '0');
      any = true;
    }
    // Après le numéro : « F » si la lampe torche de GMod est allumée.
    bool flash = false;
    for (DWORD k = 0; k < len && k < 32; k++)
      if (*reinterpret_cast<const volatile BYTE *>(slot + 64 + k) == 'F') flash = true;
    if (*reinterpret_cast<const volatile LONG64 *>(slot) != s1) continue;
    g_flashOn = flash;
    return any ? v : -1;
  }
  return -1;
}

// Renvoie -1 si inconnu.
LONG64 readRenderSeq() {
  LONG64 fromLink = readRenderSeqLink();
  if (fromLink >= 0) return fromLink;
  initSeqPaths();
  for (int i = 0; i < g_seqPaths; i++) {
    HANDLE f = CreateFileW(g_seqPath[i], GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f == INVALID_HANDLE_VALUE) continue;
    char buf[32];
    DWORD got = 0;
    BOOL ok = ReadFile(f, buf, sizeof(buf) - 1, &got, nullptr);
    CloseHandle(f);
    if (!ok || got == 0) return -1;
    LONG64 v = 0;
    bool any = false;
    for (DWORD k = 0; k < got && buf[k] >= '0' && buf[k] <= '9'; k++) {
      v = v * 10 + (buf[k] - '0');
      any = true;
    }
    return any ? v : -1;
  }
  return -1;
}

// Journal de ReShade (bin\\win64\\ReShade.log), une seule fois par message.
void note(const char *msg) { reshade::log::message(reshade::log::level::info, msg); }
bool g_notedShader = false, g_notedUpload = false, g_notedDraw = false, g_notedDsv = false, g_notedNoDepth = false;

// ---- Textures Direct3D 9 ---------------------------------------------------------------------
IDirect3DDevice9 *g_device = nullptr;
IDirect3DTexture9 *g_world = nullptr;
IDirect3DTexture9 *g_overlay = nullptr;
IDirect3DTexture9 *g_depth = nullptr; // profondeur de Minecraft (R32F)
IDirect3DPixelShader9 *g_depthShader = nullptr;
IDirect3DPixelShader9 *g_flashShader = nullptr; // lampe torche
bool g_flashShaderFailed = false;
bool g_depthShaderFailed = false;
bool g_haveDepth = false, g_pendingDepth = false;
float g_mcNear = 0.05f, g_mcFar = 512.0f;
UINT g_texW = 0, g_texH = 0;
LONG64 g_uploadedFrame = -1;
bool g_haveWorld = false, g_haveOverlay = false, g_hideOverlay = false;
bool g_triedThisFrame = false;

void releaseTextures() {
  if (g_world) g_world->Release();
  if (g_overlay) g_overlay->Release();
  if (g_depth) g_depth->Release();
  if (g_depthShader) g_depthShader->Release();
  if (g_flashShader) g_flashShader->Release();
  g_world = g_overlay = g_depth = nullptr;
  g_depthShader = nullptr;
  g_flashShader = nullptr;
  g_haveDepth = g_pendingDepth = false;
  g_texW = g_texH = 0;
  g_uploadedFrame = -1;
  g_haveWorld = g_haveOverlay = false;
}

bool ensureTextures(IDirect3DDevice9 *device, UINT w, UINT h) {
  if (device != g_device) {
    releaseTextures();
    g_device = device;
  }
  if (g_world && g_texW == w && g_texH == h) return true;
  releaseTextures();
  if (FAILED(device->CreateTexture(w, h, 1, D3DUSAGE_DYNAMIC, D3DFMT_A8R8G8B8, D3DPOOL_DEFAULT,
          &g_world, nullptr)) ||
      FAILED(device->CreateTexture(w, h, 1, D3DUSAGE_DYNAMIC, D3DFMT_A8R8G8B8, D3DPOOL_DEFAULT,
          &g_overlay, nullptr))) {
    releaseTextures();
    return false;
  }
  // Profondeur : facultative (si la carte ne sait pas, on garde l'ancien masquage de GMod).
  if (FAILED(device->CreateTexture(w, h, 1, D3DUSAGE_DYNAMIC, D3DFMT_R32F, D3DPOOL_DEFAULT, &g_depth, nullptr)))
    g_depth = nullptr;
  g_texW = w;
  g_texH = h;
  return true;
}

// Minecraft : RGBA, lignes de bas en haut (OpenGL). Direct3D : BGRA, lignes de haut en bas.
bool copyPlane(const BYTE *src, IDirect3DTexture9 *texture, UINT w, UINT h) {
  D3DLOCKED_RECT locked;
  if (FAILED(texture->LockRect(0, &locked, nullptr, D3DLOCK_DISCARD))) return false;
  for (UINT y = 0; y < h; y++) {
    const DWORD *in = reinterpret_cast<const DWORD *>(src + SIZE_T(h - 1 - y) * w * 4);
    DWORD *out = reinterpret_cast<DWORD *>(static_cast<BYTE *>(locked.pBits) + SIZE_T(y) * locked.Pitch);
    for (UINT x = 0; x < w; x++) {
      DWORD p = in[x];
      out[x] = (p & 0xFF00FF00u) | ((p & 0xFFu) << 16) | ((p >> 16) & 0xFFu);
    }
  }
  texture->UnlockRect(0);
  return true;
}

// Profondeur Minecraft : float 32 bits, lignes de bas en haut.
bool copyDepth(const BYTE *src, IDirect3DTexture9 *texture, UINT w, UINT h) {
  D3DLOCKED_RECT locked;
  if (FAILED(texture->LockRect(0, &locked, nullptr, D3DLOCK_DISCARD))) return false;
  for (UINT y = 0; y < h; y++) {
    const DWORD *in = reinterpret_cast<const DWORD *>(src + SIZE_T(h - 1 - y) * w * 4);
    DWORD *out = reinterpret_cast<DWORD *>(static_cast<BYTE *>(locked.pBits) + SIZE_T(y) * locked.Pitch);
    for (UINT x = 0; x < w; x++) out[x] = in[x];
  }
  texture->UnlockRect(0);
  return true;
}

// Envoie dans les textures l'image de Minecraft dessinée avec la même pose que celle de GMod
// (sinon la plus récente). Une fois par image de GMod.
void uploadLatest(IDirect3DDevice9 *device) {
  if (g_triedThisFrame) return;
  g_triedThisFrame = true;
  if (!openShared()) return;
  Header *h = header();
  if (h->magic != MAGIC || h->version != VERSION) return;
  LONG64 want = readRenderSeq();
  int pick = -1;
  for (int i = 0; i < 2; i++) {
    const Slot &s = h->slots[i];
    if ((s.seq & 1) || s.seq == 0) continue;
    if (want >= 0 && s.poseSeq == want) { pick = i; break; }
  }
  if (pick < 0) { // pas d'image pour cette pose : la plus récente
    LONG64 best = -1;
    for (int i = 0; i < 2; i++) {
      const Slot &s = h->slots[i];
      if ((s.seq & 1) || s.seq == 0) continue;
      if (s.frame > best) { best = s.frame; pick = i; }
    }
  }
  if (pick < 0) return;
  Slot &slot = h->slots[pick];
  LONG64 seq = slot.seq;
  if (slot.frame == g_uploadedFrame) return; // déjà dans les textures
  MemoryBarrier();
  LONG w = slot.width, height = slot.height, flags = slot.flags;
  LONG64 frame = slot.frame;
  if (w <= 0 || height <= 0 || UINT(w) > MAX_W || UINT(height) > MAX_H) return;
  if (!ensureTextures(device, UINT(w), UINT(height))) return;
  const BYTE *planes = g_view + HEADER + SIZE_T(pick) * PLANE_COUNT * PLANE_MAX;
  bool ok = copyPlane(planes, g_world, UINT(w), UINT(height));
  bool overlay = (flags & FLAG_OVERLAY) && ok && copyPlane(planes + PLANE_MAX, g_overlay, UINT(w), UINT(height));
  bool depth = (flags & FLAG_DEPTH) && ok && g_depth && copyDepth(planes + 2 * PLANE_MAX, g_depth, UINT(w), UINT(height));
  float zNear = slot.zNear, zFar = slot.zFar;
  MemoryBarrier();
  if (slot.seq != seq) return; // Minecraft a réécrit pendant la copie : on réessaiera
  g_uploadedFrame = frame;
  g_haveWorld = ok;
  g_haveOverlay = overlay;
  g_haveDepth = depth && zNear > 0.0f && zFar > zNear;
  if (g_haveDepth && !g_notedUpload) {
    g_notedUpload = true;
    note("GarryCraft : profondeur de Minecraft recue");
  }
  if (!g_haveDepth && !g_notedNoDepth) {
    g_notedNoDepth = true;
    note((flags & FLAG_DEPTH) == 0 ? "GarryCraft : image sans profondeur (cote Minecraft)"
         : !g_depth ? "GarryCraft : texture de profondeur R32F impossible"
                    : "GarryCraft : profondeur recue mais invalide (plans proche/lointain)");
  }
  if (g_haveDepth) {
    g_mcNear = zNear;
    g_mcFar = zFar;
  }
  g_hideOverlay = (flags & FLAG_HIDE_OVERLAY) != 0;
}

struct Vertex {
  float x, y, z, rhw, u, v;
};

// Dessine une texture sur toute la surface cible, avec ou sans transparence (prémultipliée).
// Tout l'état de Direct3D est sauvegardé puis restauré : GMod ne voit aucune différence.
void drawFullscreen(IDirect3DDevice9 *device, IDirect3DTexture9 *texture, IDirect3DSurface9 *target,
    bool blend) {
  IDirect3DStateBlock9 *saved = nullptr;
  if (FAILED(device->CreateStateBlock(D3DSBT_ALL, &saved))) return;
  IDirect3DSurface9 *previousTarget = nullptr;
  device->GetRenderTarget(0, &previousTarget);
  device->SetRenderTarget(0, target); // remet aussi la zone d'affichage à toute la cible

  D3DSURFACE_DESC desc;
  target->GetDesc(&desc);
  device->SetVertexShader(nullptr);
  device->SetPixelShader(nullptr);
  device->SetFVF(D3DFVF_XYZRHW | D3DFVF_TEX1);
  device->SetRenderState(D3DRS_ZENABLE, FALSE);
  device->SetRenderState(D3DRS_ZWRITEENABLE, FALSE);
  device->SetRenderState(D3DRS_ALPHATESTENABLE, FALSE);
  device->SetRenderState(D3DRS_CULLMODE, D3DCULL_NONE);
  device->SetRenderState(D3DRS_LIGHTING, FALSE);
  device->SetRenderState(D3DRS_FOGENABLE, FALSE);
  device->SetRenderState(D3DRS_STENCILENABLE, FALSE);
  device->SetRenderState(D3DRS_SCISSORTESTENABLE, FALSE);
  device->SetRenderState(D3DRS_COLORWRITEENABLE, 0xF);
  device->SetRenderState(D3DRS_SRGBWRITEENABLE, FALSE);
  device->SetRenderState(D3DRS_SEPARATEALPHABLENDENABLE, FALSE);
  device->SetRenderState(D3DRS_ALPHABLENDENABLE, blend ? TRUE : FALSE);
  device->SetRenderState(D3DRS_SRCBLEND, D3DBLEND_ONE);
  device->SetRenderState(D3DRS_DESTBLEND, D3DBLEND_INVSRCALPHA);
  device->SetRenderState(D3DRS_BLENDOP, D3DBLENDOP_ADD);
  device->SetTexture(0, texture);
  device->SetTextureStageState(0, D3DTSS_COLOROP, D3DTOP_SELECTARG1);
  device->SetTextureStageState(0, D3DTSS_COLORARG1, D3DTA_TEXTURE);
  device->SetTextureStageState(0, D3DTSS_ALPHAOP, D3DTOP_SELECTARG1);
  device->SetTextureStageState(0, D3DTSS_ALPHAARG1, D3DTA_TEXTURE);
  device->SetTextureStageState(0, D3DTSS_TEXCOORDINDEX, 0);
  device->SetTextureStageState(0, D3DTSS_TEXTURETRANSFORMFLAGS, D3DTTFF_DISABLE);
  device->SetTextureStageState(1, D3DTSS_COLOROP, D3DTOP_DISABLE);
  device->SetTextureStageState(1, D3DTSS_ALPHAOP, D3DTOP_DISABLE);
  device->SetSamplerState(0, D3DSAMP_MINFILTER, D3DTEXF_LINEAR);
  device->SetSamplerState(0, D3DSAMP_MAGFILTER, D3DTEXF_LINEAR);
  device->SetSamplerState(0, D3DSAMP_MIPFILTER, D3DTEXF_NONE);
  device->SetSamplerState(0, D3DSAMP_ADDRESSU, D3DTADDRESS_CLAMP);
  device->SetSamplerState(0, D3DSAMP_ADDRESSV, D3DTADDRESS_CLAMP);
  device->SetSamplerState(0, D3DSAMP_SRGBTEXTURE, FALSE);

  float w = float(desc.Width), h = float(desc.Height);
  Vertex quad[4] = {
      {-0.5f, -0.5f, 0.0f, 1.0f, 0.0f, 0.0f},
      {w - 0.5f, -0.5f, 0.0f, 1.0f, 1.0f, 0.0f},
      {-0.5f, h - 0.5f, 0.0f, 1.0f, 0.0f, 1.0f},
      {w - 0.5f, h - 0.5f, 0.0f, 1.0f, 1.0f, 1.0f},
  };
  device->DrawPrimitiveUP(D3DPT_TRIANGLESTRIP, 2, quad, sizeof(Vertex));

  device->SetRenderTarget(0, previousTarget);
  if (previousTarget) previousTarget->Release();
  saved->Apply();
  saved->Release();
}

// ---- Profondeur de Minecraft dans le tampon de profondeur de GMod ---------------------------
// Projection de GMod : la même que dans garrycraft_camera.lua (sceneView).
constexpr float GMOD_ZNEAR = 2.0f, GMOD_ZFAR = 30000.0f;
constexpr float SCALE = 40.0f; // unités Source par bloc

// Pixel shader ps_2_0, assemblé à la main (pas de compilateur HLSL ici) :
//   texld r0, t0, s0                   ; d = profondeur Minecraft (0..1, inversée : 1 = proche)
//   mad r1.x, r0.x, c0.x, c0.y         ; n + d (f - n)
//   rcp r1.x, r1.x
//   mul r1.x, r1.x, c0.z               ; distance (unités GMod) = f n 40 / (n + d (f - n))
//   rcp r1.x, r1.x
//   mad_sat r1.x, r1.x, c0.w, c1.x     ; profondeur GMod = F/(F-N) - F N / ((F-N) z)
//   add r2.x, r0.x, c1.y               ; ciel (d = 0) : tout au fond
//   cmp r1.x, r2.x, r1.x, c1.z
//   mov oDepth, r1.x
//   mov oC0, c1.z
// (Avec une profondeur fenêtre 0..1, la formule est la même que la projection de Minecraft
// soit en [-1, 1] ou en [0, 1].)
DWORD g_depthPs[] = {
    0xFFFF0200,
    0x0200001F, 0x80000000, 0xB0030000,             // dcl t0.xy
    0x0200001F, 0x90000000, 0xA00F0800,             // dcl_2d s0
    0x03000042, 0x800F0000, 0xB0E40000, 0xA0E40800, // texld r0, t0, s0
    0x04000004, 0x80010001, 0x80000000, 0xA0000000, 0xA0550000, // mad r1.x, r0.x, c0.x, c0.y
    0x02000006, 0x80010001, 0x80000001,             // rcp r1.x, r1.x
    0x03000005, 0x80010001, 0x80000001, 0xA0AA0000, // mul r1.x, r1.x, c0.z
    0x02000006, 0x80010001, 0x80000001,             // rcp r1.x, r1.x
    0x04000004, 0x80110001, 0x80000001, 0xA0FF0000, 0xA0000001, // mad_sat r1.x, r1.x, c0.w, c1.x
    0x03000002, 0x80010002, 0x80000000, 0xA0550001, // add r2.x, r0.x, c1.y
    0x04000058, 0x80010001, 0x80000002, 0x80000001, 0xA0AA0001, // cmp r1.x, r2.x, r1.x, c1.z
    0x02000001, 0x90010800, 0x80000001,             // mov oDepth, r1.x
    0x02000001, 0x800F0800, 0xA0AA0001,             // mov oC0, c1.z
    0x0000FFFF,
};
constexpr int DEPTH_DEST_TOKEN = 41; // index du jeton « oDepth » (masque .x, ou .xyzw en second essai)


// Le même shader en HLSL, compilé à l'exécution par d3dcompiler_47.dll (présent dans Windows) :
// bytecode garanti valide pour le pilote. Le shader assemblé à la main ne sert qu'en secours.
const char g_depthHlsl[] =
    "sampler2D depthTex : register(s0);\n"
    "float4 k0 : register(c0);\n"
    "float4 k1 : register(c1);\n"
    "struct PSOut { float4 color : COLOR0; float depth : DEPTH; };\n"
    "PSOut main(float2 uv : TEXCOORD0) {\n"
    "  float d = tex2D(depthTex, uv).r;\n"
    "  float zg = k0.z / (d * k0.x + k0.y);\n"
    "  float D = saturate(k1.x + k0.w / zg);\n"
    "  PSOut o;\n"
    "  o.color = float4(1, 1, 1, 1);\n"
    "  o.depth = d <= 0.00001 ? 1.0 : D;\n"
    "  return o;\n"
    "}\n";

struct Blob {
  virtual HRESULT __stdcall QueryInterface(const IID &, void **) = 0;
  virtual ULONG __stdcall AddRef() = 0;
  virtual ULONG __stdcall Release() = 0;
  virtual void *__stdcall GetBufferPointer() = 0;
  virtual SIZE_T __stdcall GetBufferSize() = 0;
};
typedef HRESULT(WINAPI *D3DCompileFn)(const void *, SIZE_T, const char *, const void *, void *, const char *,
    const char *, UINT, UINT, Blob **, Blob **);

IDirect3DPixelShader9 *compileShader(IDirect3DDevice9 *device, const char *src, SIZE_T srcLen, const char *what) {
  HMODULE dll = LoadLibraryW(L"d3dcompiler_47.dll");
  if (!dll) {
    note("GarryCraft : d3dcompiler_47.dll introuvable");
    return nullptr;
  }
  auto compile = reinterpret_cast<D3DCompileFn>(GetProcAddress(dll, "D3DCompile"));
  if (!compile) return nullptr;
  IDirect3DPixelShader9 *shader = nullptr;
  const char *targets[] = {"ps_2_0", "ps_2_a", "ps_3_0"};
  for (const char *target : targets) {
    Blob *code = nullptr, *errors = nullptr;
    HRESULT hr = compile(src, srcLen, what, nullptr, nullptr, "main",
        target, 0, 0, &code, &errors);
    if (errors) {
      note(static_cast<const char *>(errors->GetBufferPointer()));
      errors->Release();
    }
    if (SUCCEEDED(hr) && code) {
      HRESULT created = device->CreatePixelShader(static_cast<const DWORD *>(code->GetBufferPointer()), &shader);
      code->Release();
      if (SUCCEEDED(created)) {
        if (what[11] == 'f') { note("GarryCraft : shader de la lampe torche compile"); return shader; }
        note(target[3] == '2' && target[5] == '0' ? "GarryCraft : shader de profondeur compile (ps_2_0)"
             : target[5] == 'a' ? "GarryCraft : shader de profondeur compile (ps_2_a)"
                                : "GarryCraft : shader de profondeur compile (ps_3_0)");
        return shader;
      }
      shader = nullptr;
    } else if (code) {
      code->Release();
    }
  }
  note(what[11] == 'f' ? "GarryCraft : compilation du shader de la lampe torche impossible"
                       : "GarryCraft : compilation HLSL du shader de profondeur impossible");
  return nullptr;
}

IDirect3DPixelShader9 *compileDepthShader(IDirect3DDevice9 *device) {
  return compileShader(device, g_depthHlsl, sizeof(g_depthHlsl) - 1, "garrycraft_depth");
}

bool ensureDepthShader(IDirect3DDevice9 *device) {
  if (g_depthShader) return true;
  if (g_depthShaderFailed) return false;
  g_depthShader = compileDepthShader(device);
  if (g_depthShader) return true;
  if (FAILED(device->CreatePixelShader(g_depthPs, &g_depthShader))) {
    g_depthPs[DEPTH_DEST_TOKEN] = 0x900F0800; // certains pilotes veulent le masque complet
    if (FAILED(device->CreatePixelShader(g_depthPs, &g_depthShader))) {
      g_depthShader = nullptr;
      g_depthShaderFailed = true;
      note("GarryCraft : pixel shader de profondeur REFUSE par la carte graphique (masquage par blocs)");
      return false;
    }
  }
  if (!g_notedShader) {
    g_notedShader = true;
    note(g_depthPs[DEPTH_DEST_TOKEN] == 0x90010800 ? "GarryCraft : pixel shader de profondeur cree (oDepth .x)"
                                                   : "GarryCraft : pixel shader de profondeur cree (oDepth .xyzw)");
  }
  return true;
}

// Remplit le tampon de profondeur actuel avec celle de Minecraft (couleur intacte).
bool drawDepth(IDirect3DDevice9 *device) {
  if (!g_haveDepth || !g_depth || !ensureDepthShader(device)) return false;
  IDirect3DSurface9 *target = nullptr;
  if (FAILED(device->GetRenderTarget(0, &target)) || !target) return false;
  D3DSURFACE_DESC desc;
  target->GetDesc(&desc);
  target->Release();

  IDirect3DStateBlock9 *saved = nullptr;
  if (FAILED(device->CreateStateBlock(D3DSBT_ALL, &saved))) return false;
  D3DVIEWPORT9 vp = {0, 0, desc.Width, desc.Height, 0.0f, 1.0f};
  device->SetViewport(&vp);
  device->SetVertexShader(nullptr);
  device->SetPixelShader(g_depthShader);
  device->SetFVF(D3DFVF_XYZRHW | D3DFVF_TEX1);
  device->SetRenderState(D3DRS_ZENABLE, D3DZB_TRUE);
  device->SetRenderState(D3DRS_ZWRITEENABLE, TRUE);
  device->SetRenderState(D3DRS_ZFUNC, D3DCMP_ALWAYS);
  device->SetRenderState(D3DRS_COLORWRITEENABLE, 0);
  device->SetRenderState(D3DRS_ALPHABLENDENABLE, FALSE);
  device->SetRenderState(D3DRS_ALPHATESTENABLE, FALSE);
  device->SetRenderState(D3DRS_CULLMODE, D3DCULL_NONE);
  device->SetRenderState(D3DRS_STENCILENABLE, FALSE);
  device->SetRenderState(D3DRS_SCISSORTESTENABLE, FALSE);
  device->SetRenderState(D3DRS_FOGENABLE, FALSE);
  device->SetRenderState(D3DRS_DEPTHBIAS, 0);
  device->SetRenderState(D3DRS_SLOPESCALEDEPTHBIAS, 0);
  device->SetTexture(0, g_depth);
  device->SetSamplerState(0, D3DSAMP_MINFILTER, D3DTEXF_POINT);
  device->SetSamplerState(0, D3DSAMP_MAGFILTER, D3DTEXF_POINT);
  device->SetSamplerState(0, D3DSAMP_MIPFILTER, D3DTEXF_NONE);
  device->SetSamplerState(0, D3DSAMP_ADDRESSU, D3DTADDRESS_CLAMP);
  device->SetSamplerState(0, D3DSAMP_ADDRESSV, D3DTADDRESS_CLAMP);
  device->SetSamplerState(0, D3DSAMP_SRGBTEXTURE, FALSE);
  float n = g_mcNear, f = g_mcFar, N = GMOD_ZNEAR, F = GMOD_ZFAR;
  // Minecraft 26.3 utilise une profondeur inversée (Projection.getMatrix échange proche et
  // lointain) : d = 1 tout près, d = 0 au loin (ciel). Distance = n f / (n + d (f - n)).
  float c[8] = {f - n, n, f * n * SCALE, -F * N / (F - N), F / (F - N), -0.00001f, 1.0f, 0.0f};
  device->SetPixelShaderConstantF(0, c, 2);

  float w = float(desc.Width), h = float(desc.Height);
  Vertex quad[4] = {
      {-0.5f, -0.5f, 0.0f, 1.0f, 0.0f, 0.0f},
      {w - 0.5f, -0.5f, 0.0f, 1.0f, 1.0f, 0.0f},
      {-0.5f, h - 0.5f, 0.0f, 1.0f, 0.0f, 1.0f},
      {w - 0.5f, h - 0.5f, 0.0f, 1.0f, 1.0f, 1.0f},
  };
  HRESULT hr = device->DrawPrimitiveUP(D3DPT_TRIANGLESTRIP, 2, quad, sizeof(Vertex));
  saved->Apply();
  saved->Release();
  if (!g_notedDraw) {
    g_notedDraw = true;
    note(SUCCEEDED(hr) ? "GarryCraft : profondeur de Minecraft ecrite dans GMod" : "GarryCraft : ECHEC du dessin de la profondeur");
  }
  if (SUCCEEDED(hr) && g_link) {
    // Pour GMod (module garrycraft) : la profondeur de Minecraft est en place, plus besoin du
    // masquage approximatif par blocs.
    *reinterpret_cast<volatile ULONGLONG *>(g_link + 24) = GetTickCount64();
  }
  return SUCCEEDED(hr);
}

// ---- Lampe torche de GMod sur l'image de Minecraft --------------------------------------------
// Même aspect que la lampe de GMod (r_flashlightfov 45, portée ~750 unités = ~19 blocs) : un
// faisceau rond au centre de la vue, plus fort au cœur, qui s'atténue avec la distance réelle de
// chaque pixel (profondeur de Minecraft). Ajouté par-dessus l'image du monde ; ni le ciel, ni
// l'arme, ni le HUD ne sont touchés.
const char g_flashHlsl[] =
    "sampler2D depthTex : register(s0);\n"
    "sampler2D worldTex : register(s1);\n"
    "float4 k0 : register(c0);\n" // f - n, n, f n (blocs), 0
    "float4 k1 : register(c1);\n" // largeur/hauteur, 1/rayon, portée (blocs), intensité
    "float4 main(float2 uv : TEXCOORD0) : COLOR0 {\n"
    "  float d = tex2D(depthTex, uv).r;\n"
    "  float z = k0.z / (d * k0.x + k0.y);\n"
    "  float2 p = (uv - 0.5) * float2(k1.x, 1.0);\n"
    "  float r = length(p) * k1.y;\n"
    "  float edge = saturate(1.0 - r);\n"
    "  edge = edge * edge * (3.0 - 2.0 * edge);\n"
    "  float core = saturate(1.0 - r * 1.7);\n"
    "  float spot = edge * 0.65 + core * core * 0.55;\n"
    "  float att = saturate(1.0 - z / k1.z);\n"
    "  att = att * att / (1.0 + z * 0.08);\n"
    "  float I = spot * att * k1.w * (d > 0.00001 ? 1.0 : 0.0);\n"
    "  float3 c = tex2D(worldTex, uv).rgb;\n"
    "  return float4((c * 1.6 + 0.05) * I, 0.0);\n"
    "}\n";

void drawFlashlight(IDirect3DDevice9 *device) {
  if (!g_flashOn || !g_haveDepth || !g_depth || !g_world) return;
  if (!g_flashShader) {
    if (g_flashShaderFailed) return;
    g_flashShader = compileShader(device, g_flashHlsl, sizeof(g_flashHlsl) - 1, "garrycraft_flash");
    if (!g_flashShader) { g_flashShaderFailed = true; return; }
  }
  IDirect3DSurface9 *target = nullptr;
  if (FAILED(device->GetRenderTarget(0, &target)) || !target) return;
  D3DSURFACE_DESC desc;
  target->GetDesc(&desc);
  target->Release();
  IDirect3DStateBlock9 *saved = nullptr;
  if (FAILED(device->CreateStateBlock(D3DSBT_ALL, &saved))) return;
  D3DVIEWPORT9 vp = {0, 0, desc.Width, desc.Height, 0.0f, 1.0f};
  device->SetViewport(&vp);
  device->SetVertexShader(nullptr);
  device->SetPixelShader(g_flashShader);
  device->SetFVF(D3DFVF_XYZRHW | D3DFVF_TEX1);
  device->SetRenderState(D3DRS_ZENABLE, FALSE);
  device->SetRenderState(D3DRS_ZWRITEENABLE, FALSE);
  device->SetRenderState(D3DRS_COLORWRITEENABLE, 0x7);
  device->SetRenderState(D3DRS_ALPHABLENDENABLE, TRUE);
  device->SetRenderState(D3DRS_SEPARATEALPHABLENDENABLE, FALSE);
  device->SetRenderState(D3DRS_SRCBLEND, D3DBLEND_ONE);
  device->SetRenderState(D3DRS_DESTBLEND, D3DBLEND_ONE);
  device->SetRenderState(D3DRS_BLENDOP, D3DBLENDOP_ADD);
  device->SetRenderState(D3DRS_ALPHATESTENABLE, FALSE);
  device->SetRenderState(D3DRS_CULLMODE, D3DCULL_NONE);
  device->SetRenderState(D3DRS_STENCILENABLE, FALSE);
  device->SetRenderState(D3DRS_SCISSORTESTENABLE, FALSE);
  device->SetRenderState(D3DRS_FOGENABLE, FALSE);
  device->SetRenderState(D3DRS_SRGBWRITEENABLE, FALSE);
  for (DWORD s = 0; s < 2; s++) {
    device->SetSamplerState(s, D3DSAMP_MINFILTER, s ? D3DTEXF_LINEAR : D3DTEXF_POINT);
    device->SetSamplerState(s, D3DSAMP_MAGFILTER, s ? D3DTEXF_LINEAR : D3DTEXF_POINT);
    device->SetSamplerState(s, D3DSAMP_MIPFILTER, D3DTEXF_NONE);
    device->SetSamplerState(s, D3DSAMP_ADDRESSU, D3DTADDRESS_CLAMP);
    device->SetSamplerState(s, D3DSAMP_ADDRESSV, D3DTADDRESS_CLAMP);
    device->SetSamplerState(s, D3DSAMP_SRGBTEXTURE, FALSE);
  }
  device->SetTexture(0, g_depth);
  device->SetTexture(1, g_world);
  float n = g_mcNear, f = g_mcFar;
  float aspect = desc.Height ? float(desc.Width) / float(desc.Height) : 1.0f;
  // Rayon du faisceau : demi-angle 22,5° de GMod vu avec le champ de vision de Minecraft (70°).
  float c[8] = {f - n, n, f * n, 0.0f, aspect, 1.0f / 0.30f, 19.0f, 1.0f};
  device->SetPixelShaderConstantF(0, c, 2);
  float w = float(desc.Width), h = float(desc.Height);
  Vertex quad[4] = {
      {-0.5f, -0.5f, 0.0f, 1.0f, 0.0f, 0.0f},
      {w - 0.5f, -0.5f, 0.0f, 1.0f, 1.0f, 0.0f},
      {-0.5f, h - 0.5f, 0.0f, 1.0f, 0.0f, 1.0f},
      {w - 0.5f, h - 0.5f, 0.0f, 1.0f, 1.0f, 1.0f},
  };
  device->DrawPrimitiveUP(D3DPT_TRIANGLESTRIP, 2, quad, sizeof(Vertex));
  saved->Apply();
  saved->Release();
}

IDirect3DDevice9 *nativeDevice(reshade::api::device *device) {
  if (!device || device->get_api() != reshade::api::device_api::d3d9) return nullptr;
  return reinterpret_cast<IDirect3DDevice9 *>(static_cast<uintptr_t>(device->get_native()));
}

bool isKeyColor(const float color[4]) {
  const float key = 1.0f / 255.0f, tolerance = 0.45f / 255.0f;
  auto within = [&](float a, float b) { return a > b - tolerance && a < b + tolerance; };
  return within(color[0], key) && within(color[1], 0.0f) && within(color[2], key);
}

// ---- Événements ReShade -----------------------------------------------------------------------

// GMod efface avec la couleur clé : on dessine l'image du monde Minecraft à la place.
bool onClearRenderTarget(reshade::api::command_list *cmd_list, reshade::api::resource_view rtv,
    const float color[4], uint32_t, const reshade::api::rect *) {
  if (!isKeyColor(color)) return false;
  IDirect3DDevice9 *device = nativeDevice(cmd_list->get_device());
  if (!device || rtv.handle == 0) return false;
  uploadLatest(device);
  if (!g_haveWorld) return false; // pas d'image : effacement normal (fond transparent)
  drawFullscreen(device, g_world, reinterpret_cast<IDirect3DSurface9 *>(static_cast<uintptr_t>(rtv.handle)), false);
  g_pendingDepth = g_haveDepth; // l'effacement de la profondeur qui suit : celle de Minecraft
  return true; // la couleur n'est pas effacée ; la profondeur, si demandée, l'est juste après
}

// Juste après la couleur clé, GMod efface sa profondeur : on y met celle de Minecraft.
bool onClearDepthStencil(reshade::api::command_list *cmd_list, reshade::api::resource_view,
    const float *depth, const uint8_t *stencil, uint32_t, const reshade::api::rect *) {
  if (!g_pendingDepth || !depth) return false;
  g_pendingDepth = false;
  if (!g_notedDsv) {
    g_notedDsv = true;
    note("GarryCraft : effacement de profondeur intercepte");
  }
  IDirect3DDevice9 *device = nativeDevice(cmd_list->get_device());
  if (!device || device != g_device) return false;
  if (stencil) device->Clear(0, nullptr, D3DCLEAR_STENCIL, 0, 1.0f, *stencil);
  if (!drawDepth(device)) {
    if (stencil) device->Clear(0, nullptr, D3DCLEAR_ZBUFFER, 0, *depth, 0);
    else return false;
  }
  drawFlashlight(device);
  return true;
}

// Juste avant l'affichage : le HUD et la main de Minecraft par-dessus tout, puis signal de vie.
void onPresent(reshade::api::command_queue *, reshade::api::swapchain *swapchain,
    const reshade::api::rect *, const reshade::api::rect *, uint32_t, const reshade::api::rect *) {
  IDirect3DDevice9 *device = swapchain ? nativeDevice(swapchain->get_device()) : nullptr;
  if (device && g_device == device && g_haveOverlay && !g_hideOverlay) {
    IDirect3DSurface9 *backBuffer = nullptr;
    if (SUCCEEDED(device->GetBackBuffer(0, 0, D3DBACKBUFFER_TYPE_MONO, &backBuffer))) {
      bool began = SUCCEEDED(device->BeginScene());
      drawFullscreen(device, g_overlay, backBuffer, true);
      if (began) device->EndScene();
      backBuffer->Release();
    }
  }
  if (g_view) InterlockedIncrement64(&header()->beat);
  g_triedThisFrame = false;
  g_pendingDepth = false;
}

// Changement de résolution ou fermeture : les textures doivent être libérées avant.
void onDestroySwapchain(reshade::api::swapchain *, bool) { releaseTextures(); }
void onDestroyDevice(reshade::api::device *) {
  releaseTextures();
  g_device = nullptr;
}

} // namespace

extern "C" BOOL WINAPI DllMain(HMODULE module, DWORD reason, LPVOID) {
  switch (reason) {
  case DLL_PROCESS_ATTACH:
    if (!reshade::register_addon(module)) return FALSE;
    reshade::register_event<reshade::addon_event::clear_render_target_view>(onClearRenderTarget);
    reshade::register_event<reshade::addon_event::clear_depth_stencil_view>(onClearDepthStencil);
    reshade::register_event<reshade::addon_event::present>(onPresent);
    reshade::register_event<reshade::addon_event::destroy_swapchain>(onDestroySwapchain);
    reshade::register_event<reshade::addon_event::destroy_device>(onDestroyDevice);
    break;
  case DLL_PROCESS_DETACH:
    reshade::unregister_addon(module);
    closeShared();
    break;
  }
  return TRUE;
}
