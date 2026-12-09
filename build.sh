#!/bin/zsh
# build/VoiceInput.app を作る。Xcode は不要で、Command Line Tools の swiftc だけで通る。
set -euo pipefail
ROOT="${0:A:h}"
APP="$ROOT/build/VoiceInput.app"
MODEL="${MODEL:-$ROOT/models/ggml-large-v3-turbo-q5_0.bin}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -target "$(uname -m)-apple-macos13.0" \
  -module-cache-path "$ROOT/build/.modulecache" \
  -o "$APP/Contents/MacOS/VoiceInput" "$ROOT"/Sources/*.swift

cp "$ROOT/Resources/prompt.md" "$ROOT/Resources/dictionary.txt" "$APP/Contents/Resources/"

# 初回起動時に ~/Library/Application Support/VoiceInput/config.json へ写される既定値。
cat > "$APP/Contents/Resources/defaults.json" <<EOF
{
  "hotkey": "rightOption",
  "language": "ja",
  "whisperPath": "$(command -v whisper-cli || echo /opt/homebrew/bin/whisper-cli)",
  "modelPath": "$MODEL",
  "claudePath": "$(command -v claude || echo ~/.local/bin/claude)",
  "claudeModel": "haiku",
  "correct": true,
  "claudeTimeoutSec": 30,
  "restoreClipboard": true,
  "sounds": true
}
EOF

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.voiceinput</string>
  <key>CFBundleName</key><string>VoiceInput</string>
  <key>CFBundleDisplayName</key><string>VoiceInput</string>
  <key>CFBundleExecutable</key><string>VoiceInput</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>話した内容を文字にして入力するために、マイクを使います。音声はこの Mac の中で認識されます。</string>
</dict>
</plist>
EOF

# アドホック署名。ビルドし直すと別のアプリ扱いになり、アクセシビリティの許可を付け直す必要がある。
codesign --force --sign - --identifier local.voiceinput "$APP"
echo "built: $APP"
