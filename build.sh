#!/bin/sh
# Compila e prova la libreria con PasBuild. Uso: ./build.sh [goal di PasBuild, default: test]
# PASBUILD e BLAISE dicono dove stanno i due programmi; senza, si cercano nel PATH.
set -eu
cd "$(dirname "$0")"
# Dove sta libsqlite3: Blaise di suo cerca solo in /lib e /usr/lib. Se non la trova scrive nel
# programma il nome senza versione (libsqlite3.so), che esiste solo col pacchetto di sviluppo.
export LIBRARY_PATH="/usr/lib64:/usr/lib/x86_64-linux-gnu${LIBRARY_PATH:+:$LIBRARY_PATH}"
"${PASBUILD:-pasbuild}" "${1:-test}" --compiler "${BLAISE:-blaise}"
