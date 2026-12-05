#!/bin/bash
# Builds dist/cider-dx12-engine-<N>.tar.xz: the optional engine Cider downloads for DirectX 12 games.
#
#   dx12/wine/       winecx-gptk runtime (CrossOver 26.3's Wine changes on upstream Wine 11.23;
#                    LGPL-2.1-or-later, source: dappermint/winecx at WINECX_COMMIT) with Apple's
#                    D3DMetal 3.0 redistributables added, unmodified (Apple-signed), as Apple's
#                    Game Porting Toolkit layout expects them
#   dx12/licenses/   Apple's Game Porting Toolkit license and acknowledgements, Wine's LGPL, sources
#
# Apple's license (licenses/apple-gptk/License.rtf, section 2A(iii) and 2C) allows distributing the
# D3DMetal framework and redistributables unmodified, for non-commercial purposes, on Apple hardware.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENGINE_VERSION=1
TP="$ROOT/third_party/dx12"; mkdir -p "$TP"
OUT="$ROOT/build/dx12-engine"; DIST="$ROOT/dist"

RUNTIME_URL="https://github.com/dappermint/winecx-gptk/releases/download/runtime-v4.9.0/Libraries.tar.gz"
RUNTIME_SHA=9842da3ec082536a8b872dced01575eeb67fab42a2834bf9b00db82bdeba1717
WINECX_COMMIT=aa8cf4ad623fcd7ae7b822bbba7a147bd96b4f27
GPTK_URL="https://github.com/Gcenx/game-porting-toolkit/releases/download/Game-Porting-Toolkit-3.0-3/game-porting-toolkit-3.0-3.tar.xz"
GPTK_SHA=d377683937340f914823dbb2e1252b329cbf834ff58907d0293db8cebf0e392e

log() { printf '\033[1;35m==>\033[0m %s\n' "$*"; }
fetch() { # url dest sha
  if [ ! -f "$2" ] || [ "$(shasum -a 256 "$2" | cut -d' ' -f1)" != "$3" ]; then
    log "Downloading $(basename "$1")"; curl -fL --retry 3 -o "$2.part" "$1"; mv "$2.part" "$2"
  fi
  [ "$(shasum -a 256 "$2" | cut -d' ' -f1)" = "$3" ] || { echo "checksum mismatch: $2" >&2; exit 1; }
}
fetch "$RUNTIME_URL" "$TP/winecx-runtime.tar.gz" "$RUNTIME_SHA"
fetch "$GPTK_URL" "$TP/gptk.tar.xz" "$GPTK_SHA"

rm -rf "$OUT"; mkdir -p "$OUT/dx12/licenses" "$TP/x"
log "Unpacking"
rm -rf "$TP/x"/*; tar -xzf "$TP/winecx-runtime.tar.gz" -C "$TP/x"; tar -xJf "$TP/gptk.tar.xz" -C "$TP/x"
mv "$TP/x/Libraries/Wine" "$OUT/dx12/wine"
W="$OUT/dx12/wine"; G="$TP/x/Game Porting Toolkit.app/Contents/Resources/wine"

log "Adding D3DMetal (unmodified)"
codesign --verify --strict "$G/lib/external/D3DMetal.framework"
cp -R "$G/lib/external/D3DMetal.framework" "$G/lib/external/libd3dshared.dylib" "$W/lib/external/"
for f in atidxx64 d3d10 d3d10_1 d3d10core d3d11 d3d12 dxgi nvapi64 nvngx nvngx-on-metalfx; do
  [ -f "$G/lib/wine/x86_64-windows/$f.dll" ] || continue
  cp "$G/lib/wine/x86_64-windows/$f.dll" "$W/lib/wine/x86_64-windows/"
  if [ -L "$G/lib/wine/x86_64-unix/$f.so" ]; then
    rm -f "$W/lib/wine/x86_64-unix/$f.so"; ln -s ../../external/libd3dshared.dylib "$W/lib/wine/x86_64-unix/$f.so"
  fi
done
# Wine Mono / Gecko are not needed (Cider disables them) and are the biggest part of the runtime.
rm -rf "$W/share/wine/mono" "$W/share/wine/gecko"

log "Licenses"
L="$OUT/dx12/licenses"
cp "$ROOT/licenses/apple-gptk/License.rtf" "$L/Apple-Game-Porting-Toolkit-License.rtf"
cp "$ROOT/licenses/apple-gptk/Acknowledgements.rtf" "$L/Apple-Game-Porting-Toolkit-Acknowledgements.rtf"
cat > "$L/README.md" <<MD
# Cider DirectX 12 engine $ENGINE_VERSION

- **Wine**: winecx-gptk runtime-v4.9.0 (https://github.com/dappermint/winecx-gptk), CrossOver 26.3's
  Wine changes on Wine 11.23. LGPL-2.1-or-later. Source: https://github.com/dappermint/winecx at
  commit $WINECX_COMMIT, build recipe in the winecx-gptk repository. Its bundled libraries keep their
  own licenses.
- **D3DMetal 3.0** (Apple Game Porting Toolkit): Copyright Apple Inc. Redistributed unmodified, free
  of charge and for non-commercial purposes, as allowed by sections 2A(iii) and 2C of the license in
  this folder. For use on Apple-branded systems only. Taken from
  https://github.com/Gcenx/game-porting-toolkit (Game-Porting-Toolkit-3.0-3).
MD
echo "$ENGINE_VERSION" > "$OUT/dx12/VERSION"

mkdir -p "$DIST"
TAR="$DIST/cider-dx12-engine-$ENGINE_VERSION.tar.xz"
log "Compressing $TAR"
tar -C "$OUT" -cf - dx12 | xz -T0 -6 > "$TAR"
shasum -a 256 "$TAR"; du -h "$TAR"
