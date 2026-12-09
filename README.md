# VoiceInput

話した内容をこの Mac の中で文字にし（whisper.cpp）、Claude Code の `claude -p` で整えてから、カーソルのある場所に貼り付けるメニューバーアプリ。

- 音声認識: whisper.cpp + `models/ggml-large-v3-turbo-q5_0.bin`（ローカル、無料）
- 補正: `claude -p --model haiku`（Claude Code のサブスクの範囲。API キーは使わない）

## 新しい Mac に入れる

Homebrew と Claude Code（ログイン済み）がある Mac で:

```bash
git clone https://github.com/pukuhei/voice-input.git ~/develop/voice-input
```

```bash
~/develop/voice-input/scripts/setup.sh
```

whisper.cpp の導入、モデル（約 550MB）のダウンロード、ビルド、自動起動の登録までを行う。モデルとビルド結果はリポジトリに含めていない。

## 使い方

コードを変えたら作り直す:

```bash
./build.sh
```

```bash
open build/VoiceInput.app
```

ログイン時（再起動後を含む）の自動起動は `scripts/autostart.sh on` で登録、`scripts/autostart.sh off` で解除する。`~/Library/LaunchAgents/local.voiceinput.autostart.plist` が `build/VoiceInput.app` を開くだけなので、フォルダを動かしたら登録し直す。

1. 初回はマイクとアクセシビリティの許可を求められる。アクセシビリティは「システム設定 › プライバシーとセキュリティ › アクセシビリティ」で VoiceInput をオンにする（ホットキーの監視と ⌘V の送信に使う）。
2. **右 Option を押している間だけ録音**され、離すと 認識 → 補正 → 貼り付け まで進む。メニューバーのマイクのアイコンからも録音を始められる。
3. 処理中に続けて話してもよい。話した順に貼られる。
4. 右 Option を押したまま別のキーを打つと、ふつうのショートカットとみなして録音を捨てる。

## 設定

メニューから開ける。場所は `~/Library/Application Support/VoiceInput/`。

| ファイル | 中身 |
| --- | --- |
| `config.json` | `hotkey`（`rightOption` `leftOption` `rightCommand` `rightControl` `rightShift` `fn`）、`correct`、`claudeModel`、各コマンドとモデルのパスなど。変えたら「設定を読み直す」 |
| `dictionary.txt` | 固有名詞や専門用語。1 行 1 語。音声認識のヒントと補正の両方に渡る |
| `prompt.md` | 補正の指示文 |
| `voiceinput.log` | 処理時間と失敗の記録（話した内容は書かない） |

これらは初回起動時にアプリ同梱の既定値（`Resources/`）から作られ、その後は上書きされない。

## 確かめる

```bash
build/VoiceInput.app/Contents/MacOS/VoiceInput --selftest tmp/test.wav
```

画面を出さずに 認識 → 補正 だけを実行する。`scripts/test-pipeline.sh` は、アプリなしで同じ流れを合成音声から試す。

## 知っておくこと

- 補正には 1 回 3〜7 秒かかる（`claude` の起動と Haiku の応答）。急ぐときはメニューの「Claude で補正する」を外すと、認識結果（2 秒前後）がそのまま貼られる。
- アドホック署名なので、ビルドし直すと macOS からは別のアプリに見え、アクセシビリティの許可を付け直すことになる（一覧から VoiceInput を消して、もう一度オンにする）。
- 補正のときだけ、認識したテキストが Claude に送られる。音声そのものは Mac の外に出ない。
