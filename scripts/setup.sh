#!/bin/zsh
# 新しい Mac で、clone してからこれ 1 本で使える状態にする。
#   1. whisper.cpp を Homebrew で入れる
#   2. 音声認識モデル（約 550MB）を models/ にダウンロードする
#   3. アプリをビルドする
#   4. ログイン時の自動起動を登録して、起動する
# 何度実行してもよい（済んでいる手順は飛ばす）。
set -euo pipefail
ROOT="${0:A:h:h}"
MODEL_NAME="ggml-large-v3-turbo-q5_0.bin"
MODEL="$ROOT/models/$MODEL_NAME"
MODEL_URL="https://huggingface.co/ggerganov/whisper.cpp/resolve/main/$MODEL_NAME"
MODEL_SHA256="394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"

step() { print -P "\n%B==> $1%b"; }

step "必要なコマンドを確認"
command -v brew >/dev/null || { echo "Homebrew がありません: https://brew.sh"; exit 1; }
command -v swiftc >/dev/null || { echo "Swift がありません。xcode-select --install を実行してください"; exit 1; }
if ! command -v claude >/dev/null && [[ ! -x "$HOME/.local/bin/claude" ]]; then
  echo "Claude Code（claude コマンド）がありません。補正なしでも動きますが、補正を使うなら先に入れてログインしてください"
fi

step "whisper.cpp"
if command -v whisper-cli >/dev/null; then
  echo "入っています: $(command -v whisper-cli)"
else
  brew install whisper-cpp
fi

step "音声認識モデル"
mkdir -p "$ROOT/models"
if [[ -f "$MODEL" ]] && [[ "$(shasum -a 256 "$MODEL" | cut -d' ' -f1)" == "$MODEL_SHA256" ]]; then
  echo "あります: $MODEL"
else
  curl -fL --retry 3 -o "$MODEL.part" "$MODEL_URL"
  [[ "$(shasum -a 256 "$MODEL.part" | cut -d' ' -f1)" == "$MODEL_SHA256" ]] || { echo "モデルのハッシュが合いません"; rm -f "$MODEL.part"; exit 1; }
  mv "$MODEL.part" "$MODEL"
fi

step "ビルド"
"$ROOT/build.sh"

step "自動起動の登録と起動"
"$ROOT/scripts/autostart.sh" on

cat <<'EOF'

できました。メニューバーにマイクのアイコンが出ます。
初回はマイクとアクセシビリティの許可を求められるので、両方オンにしてください
（システム設定 › プライバシーとセキュリティ › アクセシビリティ › VoiceInput）。
右 Option を押している間だけ録音されます。
EOF
