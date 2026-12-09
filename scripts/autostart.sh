#!/bin/zsh
# ログイン時（Mac の再起動後を含む）に VoiceInput を自動で起動する設定を入り切りする。
#   scripts/autostart.sh on    登録する
#   scripts/autostart.sh off   解除する
# アプリをビルドし直さずに済むよう、アプリ本体には手を入れず LaunchAgent で `open` するだけにしている。
set -euo pipefail
ROOT="${0:A:h:h}"
APP="$ROOT/build/VoiceInput.app"
LABEL="local.voiceinput.autostart"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

case "${1:-on}" in
  on)
    [[ -d "$APP" ]] || { echo "アプリがありません。先に ./build.sh を実行してください: $APP"; exit 1; }
    mkdir -p "$HOME/Library/LaunchAgents"
    cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/usr/bin/open</string>
    <string>-g</string>
    <string>$APP</string>
  </array>
  <key>RunAtLoad</key><true/>
</dict>
</plist>
EOF
    plutil -lint "$PLIST"
    launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$UID" "$PLIST"
    echo "登録しました: $PLIST"
    ;;
  off)
    launchctl bootout "gui/$UID/$LABEL" 2>/dev/null || true
    rm -f "$PLIST"
    echo "解除しました: $PLIST"
    ;;
  *)
    echo "使い方: $0 on|off"; exit 2 ;;
esac
