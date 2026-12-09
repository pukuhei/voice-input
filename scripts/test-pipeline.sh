#!/bin/zsh
# 認識→補正の流れをアプリなしで確かめる。
#   scripts/test-pipeline.sh            合成音声でテスト
#   scripts/test-pipeline.sh 音声.wav   手持ちの音声でテスト（16kHz モノラル wav）
set -u
ROOT="${0:A:h:h}"
MODEL="$ROOT/models/ggml-large-v3-turbo-q5_0.bin"
WHISPER="${WHISPER:-/opt/homebrew/bin/whisper-cli}"
CLAUDE="${CLAUDE:-$HOME/.local/bin/claude}"
WAV="${1:-}"
mkdir -p "$ROOT/tmp"
if [[ -z "$WAV" ]]; then
  say -v Kyoko -o "$ROOT/tmp/test.aiff" "えーと、明日の午後三時から、あの、友達と映画を見に行きたいので、チケットを予約しておいてください。あ、やっぱり四時からでお願いします。"
  afconvert -f WAVE -d LEI16@16000 -c 1 "$ROOT/tmp/test.aiff" "$ROOT/tmp/test.wav"
  WAV="$ROOT/tmp/test.wav"
fi
VOCAB=$(grep -v '^#' "$ROOT/Resources/dictionary.txt" | grep -v '^$' | paste -sd '、' -)
t0=$(date +%s.%N)
RAW=$("$WHISPER" -m "$MODEL" -l ja -nt -np --prompt "$VOCAB" -f "$WAV" 2>/dev/null | tr -d '\n' | sed 's/^ *//')
t1=$(date +%s.%N)
echo "認識 ($(printf '%.1f' $((t1-t0))) 秒): $RAW"
SYS="$(cat "$ROOT/Resources/prompt.md")

## 用語
$VOCAB"
cd "$ROOT/tmp"
FIXED=$(printf '%s' "$RAW" | "$CLAUDE" -p --model haiku --system-prompt "$SYS" --tools "" --strict-mcp-config --setting-sources "" --disable-slash-commands --no-session-persistence 2>&1)
t2=$(date +%s.%N)
echo "補正 ($(printf '%.1f' $((t2-t1))) 秒): $FIXED"
