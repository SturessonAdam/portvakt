#!/bin/bash
# Bygger Portvakt.app. Med --install hamnar appen i ~/Applications och startas om.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

app="build/Portvakt.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp .build/release/Portvakt "$app/Contents/MacOS/Portvakt"
cp Support/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
echo "Byggde $app"

if [[ "${1:-}" == "--install" ]]; then
  target="$HOME/Applications/Portvakt.app"
  mkdir -p "$HOME/Applications"
  # Stäng en körande Portvakt och vänta tills den är borta (högst fem sekunder).
  pkill -x Portvakt 2>/dev/null || true
  for _ in $(seq 1 25); do pgrep -x Portvakt >/dev/null || break; sleep 0.2; done
  rm -rf "$target"
  cp -R "$app" "$target"
  open "$target"
  echo "Installerade och startade $target"
fi
