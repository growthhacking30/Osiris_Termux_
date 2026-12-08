#!/usr/bin/env bash
# =============================================================================
#  OSIRIS - instalador autoinstalable para Termux y NetHunter / Kali / Debian
#  Repo: https://github.com/simplifaisoul/osiris  (Next.js 16, MIT)
#
#  Uso:
#    bash install-osiris.sh              # instala (clona, dependencias, launcher)
#    bash install-osiris.sh --start      # instala y arranca al terminar
#    OSIRIS_DIR=~/mi-osiris bash install-osiris.sh
#
#  El mapa base funciona sin servidor propio: se activa BASEMAP_FALLBACK=openfreemap
#  (estilo oscuro de OpenFreeMap, sin clave; requiere internet).
#
#  Despues:  osiris-start            (solo este telefono: http://127.0.0.1:3000)
#            osiris-start --lan      (visible en tu red local)
#            osiris-start --prod     (build + next start; pesado en telefono)
#            osiris-update           (git pull + npm install)
# =============================================================================
set -euo pipefail

REPO_URL="https://github.com/simplifaisoul/osiris.git"
OSIRIS_DIR="${OSIRIS_DIR:-$HOME/osiris}"
OSIRIS_PORT="${OSIRIS_PORT:-3000}"
AUTO_START=0
for a in "$@"; do [ "$a" = "--start" ] && AUTO_START=1; done

C='\033[0;36m'; G='\033[0;32m'; Y='\033[1;33m'; R='\033[0;31m'; N='\033[0m'
say()  { printf "${C}[osiris]${N} %s\n" "$*"; }
ok()   { printf "${G}  ok${N} %s\n" "$*"; }
warn() { printf "${Y}  !!${N} %s\n" "$*"; }
die()  { printf "${R}[error]${N} %s\n" "$*" >&2; exit 1; }

# --- 1. Entorno -------------------------------------------------------------
IS_TERMUX=0
if [ -n "${TERMUX_VERSION:-}" ] || [[ "${PREFIX:-}" == *com.termux* ]]; then IS_TERMUX=1; fi

ARCH="$(uname -m)"
case "$ARCH" in
  aarch64|arm64|x86_64|amd64|armv7l|armv8l) ;;
  *) warn "Arquitectura $ARCH no probada" ;;
esac

if [ "$IS_TERMUX" = 1 ]; then
  say "Entorno: Termux ($ARCH)"
  BIN_DIR="$PREFIX/bin"
  SUDO=""
else
  say "Entorno: Linux / NetHunter / Kali ($ARCH)"
  BIN_DIR="$HOME/.local/bin"; mkdir -p "$BIN_DIR"
  if [ "$(id -u)" -eq 0 ]; then SUDO=""; else
    command -v sudo >/dev/null 2>&1 && SUDO="sudo" || die "Necesitas root o sudo para instalar paquetes."
  fi
fi

# --- 2. Paquetes del sistema ------------------------------------------------
node_ok() {
  command -v node >/dev/null 2>&1 || return 1
  local v; v="$(node -p 'process.versions.node')"
  local major="${v%%.*}" rest="${v#*.}"; local minor="${rest%%.*}"
  [ "$major" -gt 20 ] || { [ "$major" -eq 20 ] && [ "$minor" -ge 9 ]; }
}

if [ "$IS_TERMUX" = 1 ]; then
  say "Instalando paquetes (pkg)..."
  yes | pkg update -y >/dev/null 2>&1 || pkg update -y || true
  pkg install -y git nodejs-lts curl ca-certificates >/dev/null
  command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock || true
else
  say "Instalando paquetes (apt)..."
  export DEBIAN_FRONTEND=noninteractive
  $SUDO apt-get update -y >/dev/null
  $SUDO apt-get install -y git curl ca-certificates gnupg >/dev/null
  if ! node_ok; then
    say "Node.js >= 20.9 requerido; intentando apt..."
    $SUDO apt-get install -y nodejs npm >/dev/null 2>&1 || true
  fi
  if ! node_ok; then
    say "Instalando Node.js 22 desde NodeSource..."
    curl -fsSL https://deb.nodesource.com/setup_22.x | $SUDO -E bash - >/dev/null
    $SUDO apt-get install -y nodejs >/dev/null
  fi
fi
node_ok || die "Node.js >= 20.9 no disponible (tienes: $(node -v 2>/dev/null || echo ninguno))."
ok "node $(node -v), npm $(npm -v)"

# --- 3. Codigo --------------------------------------------------------------
PATCH_DIR="$HOME/.osiris-patches"; PATCH_FILE="$PATCH_DIR/basemap-fallback.patch"
mkdir -p "$PATCH_DIR"
cat > "$PATCH_FILE" <<'PATCH_EOF'
diff --git a/src/app/api/basemap/[...path]/route.test.ts b/src/app/api/basemap/[...path]/route.test.ts
index 314f1e1..75a16ca 100644
--- a/src/app/api/basemap/[...path]/route.test.ts
+++ b/src/app/api/basemap/[...path]/route.test.ts
@@ -29,6 +29,71 @@ describe('GET /api/basemap without a tile server', () => {
   });
 });
 
+describe('GET /api/basemap with BASEMAP_FALLBACK=openfreemap and no tile server', () => {
+  const style = { version: 8, sources: { openmaptiles: { type: 'vector', url: 'https://tiles.openfreemap.org/planet' } }, layers: [{ id: 'background', type: 'background' }] };
+
+  it('serves OpenFreeMap’s dark style, trying the next name when one is gone', async () => {
+    vi.stubEnv('BASEMAP_FALLBACK', 'openfreemap');
+    const asked: string[] = [];
+    vi.stubGlobal('fetch', vi.fn(async (url: string) => {
+      asked.push(String(url));
+      return String(url).endsWith('/dark') ? new Response(null, { status: 404 }) : Response.json(style);
+    }));
+    const res = await get('style');
+    expect(res.status).toBe(200);
+    expect((await res.json()).layers[0].id).toBe('background');
+    expect(asked).toEqual(['https://tiles.openfreemap.org/styles/dark', 'https://tiles.openfreemap.org/styles/fiord']);
+  });
+
+  it('answers 502 when OpenFreeMap serves no style', async () => {
+    vi.stubEnv('BASEMAP_FALLBACK', 'openfreemap');
+    vi.stubGlobal('fetch', vi.fn(async () => { throw new Error('offline'); }));
+    expect((await get('style')).status).toBe(502);
+  });
+
+  it('routes label fonts through this site, so a missing weight can fall back', async () => {
+    vi.stubEnv('BASEMAP_FALLBACK', 'openfreemap');
+    vi.stubGlobal('fetch', vi.fn(async () => Response.json(style)));
+    const served = await (await get('style')).json();
+    expect(served.glyphs).toBe('https://www.osirisai.live/api/basemap/fonts/{fontstack}/{range}');
+  });
+
+  it('answers a font OpenFreeMap lacks with Noto Sans Regular', async () => {
+    vi.stubEnv('BASEMAP_FALLBACK', 'openfreemap');
+    const asked: string[] = [];
+    vi.stubGlobal('fetch', vi.fn(async (url: string) => {
+      asked.push(String(url));
+      return String(url).includes('Bold') ? new Response(null, { status: 404 }) : new Response('glyphs');
+    }));
+    const res = await get('fonts/Noto Sans Bold/0-255');
+    expect(res.status).toBe(200);
+    expect(await res.text()).toBe('glyphs');
+    expect(asked).toEqual([
+      'https://tiles.openfreemap.org/fonts/Noto%20Sans%20Bold/0-255.pbf',
+      'https://tiles.openfreemap.org/fonts/Noto%20Sans%20Regular/0-255.pbf',
+    ]);
+  });
+
+  it('refuses a malformed font range', async () => {
+    vi.stubEnv('BASEMAP_FALLBACK', 'openfreemap');
+    vi.stubGlobal('fetch', vi.fn());
+    expect((await get('fonts/Noto Sans Bold/1-2')).status).toBe(404);
+    expect(fetch).not.toHaveBeenCalled();
+  });
+
+  it('proxies no tiles: they load from OpenFreeMap directly', async () => {
+    vi.stubEnv('BASEMAP_FALLBACK', 'openfreemap');
+    vi.stubGlobal('fetch', vi.fn());
+    expect((await get('tiles/x/3/4/2')).status).toBe(404);
+    expect(fetch).not.toHaveBeenCalled();
+  });
+
+  it('stays off unless asked for', async () => {
+    vi.stubGlobal('fetch', vi.fn());
+    expect((await get('style')).status).toBe(503);
+  });
+});
+
 describe('GET /api/basemap with a tile server', () => {
   beforeEach(() => {
     vi.stubEnv('BASEMAP_URL', `${SERVER}/`);
diff --git a/src/app/api/basemap/[...path]/route.ts b/src/app/api/basemap/[...path]/route.ts
index 17247c0..5874a2e 100644
--- a/src/app/api/basemap/[...path]/route.ts
+++ b/src/app/api/basemap/[...path]/route.ts
@@ -86,12 +86,58 @@ async function relay(url: string, contentType: string, cache: string): Promise<R
 
 const notFound = () => new NextResponse(null, { status: 404, headers: { 'Cache-Control': SHORT } });
 
+const OPENFREEMAP_STYLES = 'https://tiles.openfreemap.org/styles';
+const STYLE_NAME = /^[a-z0-9-]{1,32}$/i;
+
+/** A label font from OpenFreeMap; a weight it lacks is answered with Noto Sans Regular instead of no labels at all. */
+async function openFreeMapFont(stack: string, range: string): Promise<Response> {
+  const m = /^(\d{1,5})-(\d{1,5})$/.exec(range);
+  if (!FONTSTACK.test(stack) || !m || Number(m[1]) % 256 !== 0 || Number(m[2]) !== Number(m[1]) + 255 || Number(m[2]) > 65535) return notFound();
+  for (const name of [stack, 'Noto Sans Regular']) {
+    try {
+      const res = await fetch(`https://tiles.openfreemap.org/fonts/${encodeURIComponent(name)}/${range}.pbf`, { cache: 'no-store', signal: AbortSignal.timeout(10_000) });
+      if (res.ok) return new NextResponse(await res.arrayBuffer(), { headers: { 'Content-Type': 'application/x-protobuf', 'Cache-Control': MONTH } });
+    } catch { /* the fallback font */ }
+  }
+  return new NextResponse(null, { status: 502, headers: { 'Cache-Control': 'no-store' } });
+}
+
+/** OpenFreeMap's style: BASEMAP_FALLBACK_STYLE if set, else the first of its dark styles it still serves, then its light ones. */
+async function openFreeMapStyle(origin: string): Promise<Response> {
+  const wanted = process.env.BASEMAP_FALLBACK_STYLE?.trim() ?? '';
+  const names = [...(STYLE_NAME.test(wanted) ? [wanted] : []), 'dark', 'fiord', 'positron', 'liberty'];
+  for (const name of names) {
+    try {
+      const res = await fetch(`${OPENFREEMAP_STYLES}/${name}`, { cache: 'no-store', signal: AbortSignal.timeout(8_000) });
+      if (!res.ok) continue;
+      const style = await res.json();
+      if (!Array.isArray(style?.layers) || !style?.sources) continue;
+      // Labels ask for fonts by name (OSIRIS's own layers use Noto Sans Bold): they come through here so a missing weight can fall back.
+      style.glyphs = `${origin}/api/basemap/fonts/{fontstack}/{range}`;
+      return new NextResponse(JSON.stringify(style), {
+        headers: { 'Content-Type': 'application/json', 'Cache-Control': 'public, max-age=300' },
+      });
+    } catch { /* the next style */ }
+  }
+  return NextResponse.json({ error: 'OpenFreeMap did not answer with a style.' }, { status: 502, headers: { 'Cache-Control': 'no-store' } });
+}
+
 export async function GET(req: Request, { params }: { params: Promise<{ path: string[] }> }) {
   const path = (await params).path.map(part => { try { return decodeURIComponent(part); } catch { return ''; } });
   const server = process.env.BASEMAP_URL?.trim().replace(/\/+$/, '');
   const tileset = process.env.BASEMAP_TILESET?.trim() ?? '';
   const configured = !!server && /^https?:\/\//.test(server) && TILESET.test(tileset);
 
+  /* Opt-in, for installs with no tile server of their own (Termux, a laptop):
+     BASEMAP_FALLBACK=openfreemap serves OpenFreeMap's keyless dark style. Its
+     tiles, fonts and sprite load from OpenFreeMap itself, so only the style
+     document passes through here. Off unless asked for. */
+  if (!configured && process.env.BASEMAP_FALLBACK?.trim().toLowerCase() === 'openfreemap') {
+    if (path.length === 1 && path[0] === 'style') return openFreeMapStyle(publicOrigin(req));
+    if (path[0] === 'fonts' && path.length === 3) return openFreeMapFont(path[1], path[2]);
+    return notFound();
+  }
+
   if (!configured) {
     return NextResponse.json(
       { error: 'No tile server is set up: set BASEMAP_URL and BASEMAP_TILESET (see .env.example).' },
PATCH_EOF

patch_applied() { git -C "$OSIRIS_DIR" apply --reverse --check "$PATCH_FILE" >/dev/null 2>&1; }
patch_revert()  { patch_applied && git -C "$OSIRIS_DIR" apply --reverse "$PATCH_FILE" || true; }
patch_apply() {
  if patch_applied; then ok "parche del mapa base ya aplicado"
  elif git -C "$OSIRIS_DIR" apply --check "$PATCH_FILE" >/dev/null 2>&1; then
    git -C "$OSIRIS_DIR" apply "$PATCH_FILE" && ok "parche del mapa base aplicado (OpenFreeMap sin servidor propio)"
  else
    warn "el parche del mapa base no encaja con tu copia; el mapa necesitara BASEMAP_URL/BASEMAP_TILESET."
  fi
}

if [ -d "$OSIRIS_DIR/.git" ]; then
  say "Actualizando repo en $OSIRIS_DIR..."
  patch_revert
  git -C "$OSIRIS_DIR" pull --ff-only || warn "No se pudo hacer pull; sigo con la copia local."
else
  say "Clonando repo en $OSIRIS_DIR..."
  git clone --depth 1 "$REPO_URL" "$OSIRIS_DIR"
fi
patch_apply
cd "$OSIRIS_DIR"

if [ ! -f .env ]; then
  if   [ -f .env.example  ]; then cp .env.example  .env
  elif [ -f .env.template ]; then cp .env.template .env
  else : > .env; fi
fi
grep -q '^OSIRIS_PORT=' .env && sed -i "s/^OSIRIS_PORT=.*/OSIRIS_PORT=$OSIRIS_PORT/" .env || echo "OSIRIS_PORT=$OSIRIS_PORT" >> .env
# Mapa base: sin servidor de teselas propio, usar OpenFreeMap (solo si BASEMAP_URL esta vacio).
BU="$(grep -E '^BASEMAP_URL=' .env | tail -1 | cut -d= -f2-)"
if [ -z "$BU" ] && patch_applied && ! grep -q '^BASEMAP_FALLBACK=' .env; then
  printf '\nBASEMAP_FALLBACK=openfreemap\n' >> .env
fi
ok ".env listo (las claves API son opcionales)"

# --- 4. Memoria para Node ---------------------------------------------------
MEM_KB="$(awk '/MemTotal/ {print $2}' /proc/meminfo 2>/dev/null || echo 4000000)"
HEAP=$(( MEM_KB / 1024 * 60 / 100 ))
[ "$HEAP" -gt 3072 ] && HEAP=3072
[ "$HEAP" -lt 1024 ] && HEAP=1024
export NODE_OPTIONS="--max-old-space-size=$HEAP"

# --- 5. Dependencias --------------------------------------------------------
export npm_config_audit=false npm_config_fund=false npm_config_update_notifier=false
if [ "$IS_TERMUX" = 1 ]; then
  # Termux (Android/bionic): sin binario nativo de SWC ni de sharp. Se omiten
  # scripts de instalacion y Next usa el SWC en WebAssembly + webpack.
  say "npm install (Termux, sin scripts nativos)..."
  npm ci --ignore-scripts --no-audit --no-fund || npm install --ignore-scripts --no-audit --no-fund
  NEXT_V="$(node -p "require('./node_modules/next/package.json').version")"
  say "Instalando SWC WebAssembly para next@$NEXT_V..."
  npm install --no-save --ignore-scripts --no-audit --no-fund "@next/swc-wasm-nodejs@$NEXT_V" \
    || warn "No se pudo instalar @next/swc-wasm-nodejs; Next intentara descargarlo al arrancar."
  # sharp (solo lo usa el modulo de vision/camaras): intento best-effort via WASM
  npm install --no-save --ignore-scripts --no-audit --no-fund --cpu=wasm32 sharp >/dev/null 2>&1 \
    || warn "sharp no disponible en Termux: la deteccion en camaras puede no funcionar; el resto si."
else
  say "npm ci..."
  npm ci --no-audit --no-fund || npm install --no-audit --no-fund
fi
say "Preparando worker de MapLibre..."
node tools/prepare-map-worker.mjs
ok "dependencias listas"

# --- 6. Launchers -----------------------------------------------------------
if [ "$IS_TERMUX" = 1 ]; then NEXT_FLAGS="--webpack"; else NEXT_FLAGS=""; fi

cat > "$BIN_DIR/osiris-start" <<EOF
#!/usr/bin/env bash
# Arranca OSIRIS.  Opciones: --lan  --prod  --port N
set -e
cd "$OSIRIS_DIR"
HOST=127.0.0.1; PORT=\$(grep -E '^OSIRIS_PORT=' .env 2>/dev/null | cut -d= -f2); PORT=\${PORT:-$OSIRIS_PORT}; MODE=dev
while [ \$# -gt 0 ]; do
  case "\$1" in
    --lan)  HOST=0.0.0.0 ;;
    --prod) MODE=prod ;;
    --port) shift; PORT="\$1" ;;
  esac; shift
done
export NODE_OPTIONS="--max-old-space-size=$HEAP"
export NEXT_TELEMETRY_DISABLED=1
command -v termux-wake-lock >/dev/null 2>&1 && termux-wake-lock || true
node tools/prepare-map-worker.mjs
echo "OSIRIS -> http://\$([ \$HOST = 0.0.0.0 ] && echo '<IP-del-telefono>' || echo 127.0.0.1):\$PORT  (modo \$MODE)"
echo "La primera carga compila y puede tardar varios minutos en telefono."
if [ "\$MODE" = prod ]; then
  [ -d .next ] || npx next build $NEXT_FLAGS
  exec npx next start -H "\$HOST" -p "\$PORT"
else
  exec npx next dev $NEXT_FLAGS -H "\$HOST" -p "\$PORT"
fi
EOF

cat > "$BIN_DIR/osiris-update" <<EOF
#!/usr/bin/env bash
set -e
cd "$OSIRIS_DIR"
git apply --reverse --check "$PATCH_FILE" 2>/dev/null && git apply --reverse "$PATCH_FILE" || true
git pull --ff-only
git apply --check "$PATCH_FILE" 2>/dev/null && git apply "$PATCH_FILE" || true
$( [ "$IS_TERMUX" = 1 ] && echo 'npm ci --ignore-scripts --no-audit --no-fund || npm install --ignore-scripts --no-audit --no-fund' || echo 'npm ci --no-audit --no-fund || npm install --no-audit --no-fund' )
$( [ "$IS_TERMUX" = 1 ] && echo 'npm install --no-save --ignore-scripts --no-audit --no-fund "@next/swc-wasm-nodejs@$(node -p "require(\"./node_modules/next/package.json\").version")" || true' )
rm -rf .next
node tools/prepare-map-worker.mjs
echo "OSIRIS actualizado."
EOF
chmod +x "$BIN_DIR/osiris-start" "$BIN_DIR/osiris-update"

case ":$PATH:" in *":$BIN_DIR:"*) ;; *)
  # El directorio de los comandos no esta en PATH (Kali/NetHunter): agregarlo a bash y zsh.
  LINE="export PATH=\"\$PATH:$BIN_DIR\"  # osiris"
  for rc in "$HOME/.bashrc" "$HOME/.zshrc"; do
    if [ -f "$rc" ] || [ "$rc" = "$HOME/.bashrc" ]; then
      grep -qF "# osiris" "$rc" 2>/dev/null || printf '\n%s\n' "$LINE" >> "$rc"
    fi
  done
  export PATH="$PATH:$BIN_DIR"
  warn "PATH actualizado en ~/.bashrc y ~/.zshrc. En esta terminal ejecuta:  export PATH=\"\$PATH:$BIN_DIR\""
esac

printf "\n${G}Instalacion completa.${N}\n"
printf "  Iniciar:  ${C}osiris-start${N}   y abre  http://127.0.0.1:%s  en el navegador\n" "$OSIRIS_PORT"
printf "  Red local: osiris-start --lan   |  Actualizar: osiris-update\n\n"

if [ "$AUTO_START" = 1 ]; then exec "$BIN_DIR/osiris-start"; fi
