// Module binaire GarryCraft pour Garry's Mod (64 bits) : gmcl_garrycraft_win64.dll / gmsv_garrycraft_win64.dll.
//
// Canal direct en mémoire partagée entre Minecraft et GMod, à la place des fichiers texte de
// garrysmod/data/garrycraft. Chaque « fichier » (pose, terrain, mobs, événements...) devient un
// emplacement de la mémoire « Local\GarryCraftLink1 », protégé par un numéro de séquence (impair
// pendant l'écriture) : on ne lit jamais un contenu à moitié écrit, et sans passer par le disque.
//
// <pre>
// En-tête (4096 octets, petit-boutiste)
//   0 int magie "GCLK"  4 int version (1)
//   8 long battement de GMod (GetTickCount64, ms)   16 long battement de Minecraft
//   24 long : dernière fois que le compositeur a mis la profondeur de Minecraft dans GMod
// Emplacement i (0..15) à 4096 + i × 1 Mio :
//   +0 long séquence (impaire pendant l'écriture)  +8 int longueur   +64 données (1 Mio - 64)
// </pre>
//
// L'API Lua est appelée par les fonctions exportées de lua_shared.dll (LuaJIT), trouvées au
// chargement : aucun en-tête de GMod n'est nécessaire. Si l'une manque, le module ne fait rien et
// GarryCraft continue avec les fichiers.
//
// Lua : table globale GarryCraftLink
//   Read(i) -> texte ou nil (jamais écrit / illisible), séquence
//   Seq(i) -> séquence (0 = jamais écrit)
//   Write(i, texte) -> vrai si écrit     Append(i, texte) -> vrai si ajouté (faux si plein)
//   Beat()  (battement de GMod)          PeerAlive() -> Minecraft a battu il y a moins de 1,5 s
//   DepthActive() -> profondeur de Minecraft posée par le compositeur (masquage exact)
#include <windows.h>

typedef struct lua_State lua_State;
typedef int (*lua_CFunction)(lua_State *);
typedef double lua_Number;

#define LUA_GLOBALSINDEX (-10002)

typedef void (*t_createtable)(lua_State *, int, int);
typedef void (*t_pushcclosure)(lua_State *, lua_CFunction, int);
typedef void (*t_setfield)(lua_State *, int, const char *);
typedef void (*t_pushlstring)(lua_State *, const char *, size_t);
typedef void (*t_pushnumber)(lua_State *, lua_Number);
typedef void (*t_pushboolean)(lua_State *, int);
typedef void (*t_pushnil)(lua_State *);
typedef const char *(*t_tolstring)(lua_State *, int, size_t *);
typedef lua_Number (*t_tonumber)(lua_State *, int);

static t_createtable p_createtable;
static t_pushcclosure p_pushcclosure;
static t_setfield p_setfield;
static t_pushlstring p_pushlstring;
static t_pushnumber p_pushnumber;
static t_pushboolean p_pushboolean;
static t_pushnil p_pushnil;
static t_tolstring p_tolstring;
static t_tonumber p_tonumber;

static const unsigned MAGIC = 0x4B4C4347; // "GCLK"
static const unsigned VERSION = 1;
static const unsigned long long HEADER = 4096;
static const unsigned long long STRIDE = 1 << 20;
static const unsigned long long SLOT_DATA = 64;
static const unsigned long long CAPACITY = STRIDE - SLOT_DATA;
static const int SLOTS = 16;
static const unsigned long long MAP_SIZE = HEADER + SLOTS * STRIDE;

static HANDLE g_map;
static unsigned char *g_view;
static char *g_scratch; // copie de lecture (1 Mio)

static void copyBytes(void *dst, const void *src, size_t n) {
  unsigned char *d = static_cast<unsigned char *>(dst);
  const unsigned char *s = static_cast<const unsigned char *>(src);
  size_t q = n / 8;
  for (size_t i = 0; i < q; i++) {
    unsigned long long v;
    __builtin_memcpy_inline(&v, s + i * 8, 8);
    __builtin_memcpy_inline(d + i * 8, &v, 8);
  }
  for (size_t i = q * 8; i < n; i++) d[i] = s[i];
}

static bool openLink() {
  if (g_view) return true;
  g_map = CreateFileMappingW(INVALID_HANDLE_VALUE, nullptr, PAGE_READWRITE, (DWORD)(MAP_SIZE >> 32), (DWORD)MAP_SIZE,
                             L"Local\\GarryCraftLink1");
  if (!g_map) return false;
  g_view = static_cast<unsigned char *>(MapViewOfFile(g_map, FILE_MAP_ALL_ACCESS, 0, 0, MAP_SIZE));
  if (!g_view) {
    CloseHandle(g_map);
    g_map = nullptr;
    return false;
  }
  g_scratch = static_cast<char *>(VirtualAlloc(nullptr, CAPACITY, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE));
  if (!g_scratch) {
    UnmapViewOfFile(g_view);
    CloseHandle(g_map);
    g_view = nullptr;
    g_map = nullptr;
    return false;
  }
  unsigned *h = reinterpret_cast<unsigned *>(g_view);
  if (__atomic_load_n(&h[0], __ATOMIC_ACQUIRE) != MAGIC || h[1] != VERSION) {
    h[1] = VERSION;
    __atomic_store_n(&h[0], MAGIC, __ATOMIC_RELEASE);
  }
  return true;
}

static unsigned long long *seqOf(int i) {
  return reinterpret_cast<unsigned long long *>(g_view + HEADER + i * STRIDE);
}
static unsigned *lenOf(int i) {
  return reinterpret_cast<unsigned *>(g_view + HEADER + i * STRIDE + 8);
}
static unsigned char *dataOf(int i) { return g_view + HEADER + i * STRIDE + SLOT_DATA; }
static unsigned long long *beat(int who) { return reinterpret_cast<unsigned long long *>(g_view + 8 + who * 8); }

static int slotArg(lua_State *L) {
  lua_Number n = p_tonumber(L, 1);
  int i = (int)n;
  return (i >= 0 && i < SLOTS && (lua_Number)i == n) ? i : -1;
}

static int l_read(lua_State *L) {
  int i = slotArg(L);
  if (i < 0 || !g_view) { p_pushnil(L); return 1; }
  for (int tries = 0; tries < 64; tries++) {
    unsigned long long s1 = __atomic_load_n(seqOf(i), __ATOMIC_ACQUIRE);
    if (s1 == 0) { p_pushnil(L); return 1; }
    if (s1 & 1) { YieldProcessor(); continue; }
    unsigned len = __atomic_load_n(lenOf(i), __ATOMIC_RELAXED);
    if (len > CAPACITY) { p_pushnil(L); return 1; }
    copyBytes(g_scratch, dataOf(i), len);
    __atomic_thread_fence(__ATOMIC_ACQUIRE);
    unsigned long long s2 = __atomic_load_n(seqOf(i), __ATOMIC_RELAXED);
    if (s1 != s2) continue;
    p_pushlstring(L, g_scratch, len);
    p_pushnumber(L, (lua_Number)s1);
    return 2;
  }
  p_pushnil(L);
  return 1;
}

static int l_seq(lua_State *L) {
  int i = slotArg(L);
  p_pushnumber(L, (i < 0 || !g_view) ? 0 : (lua_Number)__atomic_load_n(seqOf(i), __ATOMIC_ACQUIRE));
  return 1;
}

static int store(lua_State *L, bool append) {
  int i = slotArg(L);
  size_t n = 0;
  const char *s = p_tolstring(L, 2, &n);
  if (i < 0 || !g_view || !s) { p_pushboolean(L, 0); return 1; }
  unsigned long long *seq = seqOf(i);
  unsigned long long s0 = __atomic_load_n(seq, __ATOMIC_RELAXED);
  if (s0 & 1) s0++; // écrivain précédent interrompu
  unsigned start = append ? __atomic_load_n(lenOf(i), __ATOMIC_RELAXED) : 0;
  if (append && (s0 == 0 || start > CAPACITY)) { p_pushboolean(L, 0); return 1; }
  if (start + n > CAPACITY) { p_pushboolean(L, 0); return 1; }
  __atomic_store_n(seq, s0 + 1, __ATOMIC_RELAXED);
  __atomic_thread_fence(__ATOMIC_RELEASE);
  copyBytes(dataOf(i) + start, s, n);
  __atomic_store_n(lenOf(i), (unsigned)(start + n), __ATOMIC_RELAXED);
  __atomic_store_n(seq, s0 + 2, __ATOMIC_RELEASE);
  p_pushboolean(L, 1);
  return 1;
}
static int l_write(lua_State *L) { return store(L, false); }
static int l_append(lua_State *L) { return store(L, true); }

static int l_beat(lua_State *L) {
  if (g_view) __atomic_store_n(beat(0), (unsigned long long)GetTickCount64(), __ATOMIC_RELEASE);
  return 0;
}

static int l_peer(lua_State *L) {
  bool alive = false;
  if (g_view) {
    unsigned long long b = __atomic_load_n(beat(1), __ATOMIC_ACQUIRE);
    unsigned long long now = GetTickCount64();
    alive = b != 0 && now >= b && now - b < 1500;
  }
  p_pushboolean(L, alive);
  return 1;
}

// Le compositeur (ReShade) a-t-il mis la profondeur de Minecraft dans GMod il y a peu ?
// (il écrit l'heure à l'octet 24 de l'en-tête)
static int l_depth(lua_State *L) {
  bool on = false;
  if (g_view) {
    unsigned long long t = __atomic_load_n(reinterpret_cast<unsigned long long *>(g_view + 24), __ATOMIC_ACQUIRE);
    unsigned long long now = GetTickCount64();
    on = t != 0 && now >= t && now - t < 500;
  }
  p_pushboolean(L, on);
  return 1;
}

template <typename T> static bool find(HMODULE m, const char *name, T &out) {
  out = reinterpret_cast<T>(GetProcAddress(m, name));
  return out != nullptr;
}

extern "C" __declspec(dllexport) int gmod13_open(lua_State *L) {
  HMODULE lua = GetModuleHandleA("lua_shared.dll");
  if (!lua) return 0;
  if (!find(lua, "lua_createtable", p_createtable) || !find(lua, "lua_pushcclosure", p_pushcclosure) ||
      !find(lua, "lua_setfield", p_setfield) || !find(lua, "lua_pushlstring", p_pushlstring) ||
      !find(lua, "lua_pushnumber", p_pushnumber) || !find(lua, "lua_pushboolean", p_pushboolean) ||
      !find(lua, "lua_pushnil", p_pushnil) || !find(lua, "lua_tolstring", p_tolstring) ||
      !find(lua, "lua_tonumber", p_tonumber))
    return 0;
  if (!openLink()) return 0;
  p_createtable(L, 0, 8);
  struct { const char *name; lua_CFunction fn; } fns[] = {
      {"Read", l_read}, {"Seq", l_seq}, {"Write", l_write}, {"Append", l_append},
      {"Beat", l_beat}, {"PeerAlive", l_peer}, {"DepthActive", l_depth}};
  for (auto &f : fns) {
    p_pushcclosure(L, f.fn, 0);
    p_setfield(L, -2, f.name);
  }
  p_setfield(L, LUA_GLOBALSINDEX, "GarryCraftLink");
  return 0;
}

extern "C" __declspec(dllexport) int gmod13_close(lua_State *) { return 0; }

extern "C" BOOL WINAPI DllMain(HMODULE, DWORD, LPVOID) { return TRUE; }
