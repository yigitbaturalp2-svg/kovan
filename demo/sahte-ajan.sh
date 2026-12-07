#!/bin/bash
# herdr-app / herdr-core içinde gerçek ajan çalıştırmadan Kovan'ı denemek için.
# Bulunduğu terminale OSC 7501 ile ajan durumu bildirir (herdr'nin kenar çubuğu da görür).
#   bash demo/sahte-ajan.sh claude     # her terminalde farklı bir ad verin: codex, gemini...
app=${1:-claude}
while true; do
  for s in working working blocked working idle done; do
    printf '\033]7501;state=%s:app=%s\033\\' "$s" "$app"
    sleep $(( (RANDOM % 4) + 1 ))
  done
done
