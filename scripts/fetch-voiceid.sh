#!/usr/bin/env bash
# Downloads the on-device voice-ID model used to make "Hey Jarvis" respond only to
# your voice (free, open source, Apache-2.0): the CAM++ speaker-embedding model
# (English, VoxCeleb), into ./vendor/models (gitignored). Run once: make voiceid
# The sherpa-onnx library itself comes from SwiftPM (the engine, jarvis-dictate).
set -euo pipefail

MODEL="3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx"
MODEL_URL="https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/${MODEL}"

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VENDOR="$ROOT/vendor"
mkdir -p "$VENDOR/models"

if [ ! -f "$VENDOR/models/$MODEL" ]; then
  echo "Downloading voice-ID model ($MODEL, ~28 MB)…"
  curl -fL --progress-bar -o "$VENDOR/models/$MODEL.part" "$MODEL_URL"
  mv "$VENDOR/models/$MODEL.part" "$VENDOR/models/$MODEL"
fi

echo "Voice ID model ready in $VENDOR/models"
