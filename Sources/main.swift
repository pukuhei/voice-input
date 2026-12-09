import AppKit
import AVFoundation
import ApplicationServices

// MARK: - 設定

struct Config: Codable {
    var hotkey = "rightOption"
    var language = "ja"
    var whisperPath = "/opt/homebrew/bin/whisper-cli"
    var modelPath = ""
    var claudePath = "~/.local/bin/claude"
    var claudeModel = "haiku"
    var correct = true
    var claudeTimeoutSec = 30.0
    var restoreClipboard = true
    var sounds = true

    init() {}

    // 設定ファイルに無いキーは既定値で補う。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        hotkey = try c.decodeIfPresent(String.self, forKey: .hotkey) ?? d.hotkey
        language = try c.decodeIfPresent(String.self, forKey: .language) ?? d.language
        whisperPath = try c.decodeIfPresent(String.self, forKey: .whisperPath) ?? d.whisperPath
        modelPath = try c.decodeIfPresent(String.self, forKey: .modelPath) ?? d.modelPath
        claudePath = try c.decodeIfPresent(String.self, forKey: .claudePath) ?? d.claudePath
        claudeModel = try c.decodeIfPresent(String.self, forKey: .claudeModel) ?? d.claudeModel
        correct = try c.decodeIfPresent(Bool.self, forKey: .correct) ?? d.correct
        claudeTimeoutSec = try c.decodeIfPresent(Double.self, forKey: .claudeTimeoutSec) ?? d.claudeTimeoutSec
        restoreClipboard = try c.decodeIfPresent(Bool.self, forKey: .restoreClipboard) ?? d.restoreClipboard
        sounds = try c.decodeIfPresent(Bool.self, forKey: .sounds) ?? d.sounds
    }
}

enum Paths {
    static let support = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("VoiceInput")
    static let config = support.appendingPathComponent("config.json")
    static let prompt = support.appendingPathComponent("prompt.md")
    static let dictionary = support.appendingPathComponent("dictionary.txt")
    static let work = support.appendingPathComponent("work")
    static let log = support.appendingPathComponent("voiceinput.log")
}

func expand(_ path: String) -> String { (path as NSString).expandingTildeInPath }

/// 時間と失敗だけを記録する。話した内容は書かない。
func log(_ message: String) {
    let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
    guard let data = line.data(using: .utf8) else { return }
    if let handle = try? FileHandle(forWritingTo: Paths.log) {
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    } else {
        try? data.write(to: Paths.log)
    }
}

/// 初回起動時に、設定・プロンプト・用語辞書をアプリ同梱の既定値から作る。
func ensureSupportFiles() {
    let fm = FileManager.default
    try? fm.createDirectory(at: Paths.work, withIntermediateDirectories: true)
    let defaults: [(String, String, URL)] = [
        ("defaults", "json", Paths.config),
        ("prompt", "md", Paths.prompt),
        ("dictionary", "txt", Paths.dictionary),
    ]
    for (name, ext, dest) in defaults where !fm.fileExists(atPath: dest.path) {
        if let src = Bundle.main.url(forResource: name, withExtension: ext) {
            try? fm.copyItem(at: src, to: dest)
        }
    }
}

func loadConfig() -> Config {
    guard let data = try? Data(contentsOf: Paths.config) else { return Config() }
    do {
        return try JSONDecoder().decode(Config.self, from: data)
    } catch {
        log("config.json を読めなかったので既定値を使う: \(error)")
        return Config()
    }
}

func saveConfig(_ config: Config) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    if let data = try? encoder.encode(config) { try? data.write(to: Paths.config) }
}

func loadVocabulary() -> [String] {
    guard let text = try? String(contentsOf: Paths.dictionary, encoding: .utf8) else { return [] }
    return text.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.hasPrefix("#") }
}

// MARK: - 外部コマンド

struct RunResult {
    let status: Int32
    let output: String
    let timedOut: Bool
}

func run(_ path: String, _ args: [String], stdin: String? = nil, cwd: URL? = nil, timeout: Double) -> RunResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    if let cwd { process.currentDirectoryURL = cwd }

    // Finder から起動すると PATH が最小限なので補う。Claude Code のセッション内から
    // 起動された場合に備えて、そのセッション用の環境変数は引き継がない。
    var env = ProcessInfo.processInfo.environment.filter { key, _ in
        key != "CLAUDECODE" && !key.hasPrefix("CLAUDE_CODE")
    }
    let extra = ["/opt/homebrew/bin", "/usr/local/bin", expand("~/.local/bin")]
    env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
    process.environment = env

    let outPipe = Pipe()
    let inPipe = Pipe()
    process.standardOutput = outPipe
    process.standardError = FileHandle.nullDevice
    if stdin != nil { process.standardInput = inPipe } else { process.standardInput = FileHandle.nullDevice }

    do { try process.run() } catch {
        log("起動できない: \(path): \(error.localizedDescription)")
        return RunResult(status: -1, output: "", timedOut: false)
    }

    final class Flag { var value = false }
    let timedOut = Flag()
    let killer = DispatchWorkItem {
        if process.isRunning {
            timedOut.value = true
            process.terminate()
        }
    }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)

    if let stdin {
        inPipe.fileHandleForWriting.write(Data(stdin.utf8))
        try? inPipe.fileHandleForWriting.close()
    }
    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    killer.cancel()
    return RunResult(
        status: process.terminationStatus,
        output: String(data: data, encoding: .utf8) ?? "",
        timedOut: timedOut.value)
}

// MARK: - 認識と補正

/// 無音や雑音のときに Whisper が出しがちな定型文。
func isNoise(_ text: String) -> Bool {
    let stripped = text.filter { !$0.isWhitespace && !"。、.,!！?？".contains($0) }
    let phrases = [
        "ご視聴ありがとうございました", "ご視聴ありがとうございます",
        "ご清聴ありがとうございました", "チャンネル登録お願いします",
        "チャンネル登録をお願いいたします",
    ]
    if phrases.contains(stripped) { return true }
    // 「(音楽)」「[拍手]」のような注記だけの結果
    if let first = stripped.first, let last = stripped.last,
       "([（【".contains(first), ")]）】".contains(last) { return true }
    return false
}

/// wav を whisper.cpp で文字にする。失敗したら nil。
func transcribe(_ wav: URL, _ config: Config, vocabulary: [String]) -> String? {
    var args = ["-m", expand(config.modelPath), "-l", config.language, "-nt", "-np", "-f", wav.path]
    if !vocabulary.isEmpty { args += ["--prompt", vocabulary.joined(separator: "、")] }
    let started = Date()
    let result = run(expand(config.whisperPath), args, timeout: 120)
    log(String(format: "whisper status=%d %.1fs", result.status, Date().timeIntervalSince(started)))
    guard result.status == 0 else { return nil }
    let separator = ["ja", "zh"].contains(config.language) ? "" : " "
    return result.output.split(whereSeparator: \.isNewline)
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
        .joined(separator: separator)
}

/// 認識結果を Claude Code（claude -p）で整える。失敗したら nil。
func correct(_ raw: String, _ config: Config, vocabulary: [String]) -> String? {
    guard var system = try? String(contentsOf: Paths.prompt, encoding: .utf8) else {
        log("prompt.md を読めない")
        return nil
    }
    if !vocabulary.isEmpty { system += "\n\n## 用語\n" + vocabulary.joined(separator: "\n") }
    // ツールなし・MCP なし・設定ファイルなしで、整形だけをさせる。
    let args = [
        "-p", "--model", config.claudeModel,
        "--system-prompt", system,
        "--tools", "",
        "--strict-mcp-config",
        "--setting-sources", "",
        "--disable-slash-commands",
        "--no-session-persistence",
    ]
    let started = Date()
    let result = run(expand(config.claudePath), args, stdin: raw, cwd: Paths.work, timeout: config.claudeTimeoutSec)
    log(String(format: "claude status=%d timedOut=%@ %.1fs",
               result.status, result.timedOut ? "yes" : "no", Date().timeIntervalSince(started)))
    guard result.status == 0, !result.timedOut else { return nil }
    return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
}

// MARK: - 画面下に出す状態表示

final class HUD {
    private let panel: NSPanel
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 44),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let background = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 240, height: 44))
        background.material = .hudWindow
        background.state = .active
        background.blendingMode = .behindWindow
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        background.autoresizingMask = [.width, .height]

        label.alignment = .center
        label.font = .systemFont(ofSize: 14, weight: .medium)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.frame = background.bounds.insetBy(dx: 14, dy: 12)
        label.autoresizingMask = [.width, .height]
        background.addSubview(label)
        panel.contentView = background
    }

    func show(_ text: String, for seconds: Double? = nil) {
        hideWork?.cancel()
        hideWork = nil
        label.stringValue = text
        let width = min(max(label.attributedStringValue.size().width + 56, 160), 640)
        let frame = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        panel.setFrame(NSRect(x: frame.midX - width / 2, y: frame.minY + 80, width: width, height: 44), display: true)
        panel.orderFrontRegardless()
        if let seconds {
            let work = DispatchWorkItem { [weak self] in self?.panel.orderOut(nil) }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
        }
    }

    func hide() {
        hideWork?.cancel()
        hideWork = nil
        panel.orderOut(nil)
    }
}

// MARK: - アプリ本体

struct Hotkey {
    let code: UInt16
    let flag: NSEvent.ModifierFlags
    let label: String
}

let hotkeys: [String: Hotkey] = [
    "rightOption": Hotkey(code: 61, flag: .option, label: "右 Option"),
    "leftOption": Hotkey(code: 58, flag: .option, label: "左 Option"),
    "rightCommand": Hotkey(code: 54, flag: .command, label: "右 Command"),
    "rightControl": Hotkey(code: 62, flag: .control, label: "右 Control"),
    "rightShift": Hotkey(code: 60, flag: .shift, label: "右 Shift"),
    "fn": Hotkey(code: 63, flag: .function, label: "fn"),
]

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var config = Config()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let hud = HUD()
    private let pipeline = DispatchQueue(label: "voiceinput.pipeline")

    private var recorder: AVAudioRecorder?
    private var recordingURL: URL?
    private var startedByHotkey = false
    private var pending = 0
    private var monitors: [Any] = []
    private var trustTimer: Timer?
    private var ignoreKeysUntil = Date.distantPast

    private var lastResult = ""
    private var savedClipboard: [[NSPasteboard.PasteboardType: Data]]?
    private var restoreWork: DispatchWorkItem?

    private var hotkey: Hotkey { hotkeys[config.hotkey] ?? hotkeys["rightOption"]! }

    func applicationDidFinishLaunching(_ notification: Notification) {
        ensureSupportFiles()
        config = loadConfig()
        log("起動 hotkey=\(config.hotkey) correct=\(config.correct)")

        AVCaptureDevice.requestAccess(for: .audio) { granted in
            if !granted { log("マイクの許可がない") }
        }
        // ホットキーの監視と貼り付けにはアクセシビリティの許可が要る。無ければ設定画面への案内を出す。
        let prompt = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(prompt)
        installMonitors()
        if !trusted {
            trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                guard AXIsProcessTrusted() else { return }
                timer.invalidate()
                self?.installMonitors()
                self?.updateUI()
                self?.hud.show("準備できました（\(self?.hotkey.label ?? "") を押している間だけ録音）", for: 3)
            }
        }
        updateUI()
    }

    // MARK: ホットキー

    private func installMonitors() {
        monitors.forEach { NSEvent.removeMonitor($0) }
        monitors = []
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handle(event)
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            self?.handle(event)
            return event
        }) { monitors.append(monitor) }
    }

    private func handle(_ event: NSEvent) {
        if event.type == .keyDown {
            // 修飾キーを押したまま別のキーを打った＝ふつうのショートカットなので、録音を捨てる。
            // 自分が送った ⌘V は数えない。
            if recorder != nil, startedByHotkey, Date() > ignoreKeysUntil { stopRecording(cancel: true) }
            return
        }
        guard event.keyCode == hotkey.code else { return }
        let down = event.modifierFlags.contains(hotkey.flag)
        if down, recorder == nil {
            startRecording(byHotkey: true)
        } else if !down, recorder != nil, startedByHotkey {
            stopRecording(cancel: false)
        }
    }

    // MARK: 録音

    private func startRecording(byHotkey: Bool) {
        guard recorder == nil else { return }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            hud.show("マイクの許可がありません（システム設定 › プライバシーとセキュリティ › マイク）", for: 4)
            AVCaptureDevice.requestAccess(for: .audio) { _ in }
            return
        }
        let url = Paths.work.appendingPathComponent("rec-\(Int(Date().timeIntervalSince1970 * 1000)).wav")
        // whisper.cpp がそのまま読める 16kHz・モノラル・16bit の wav で録る。
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        do {
            let newRecorder = try AVAudioRecorder(url: url, settings: settings)
            guard newRecorder.record() else { throw NSError(domain: "VoiceInput", code: 1) }
            recorder = newRecorder
            recordingURL = url
            startedByHotkey = byHotkey
            if config.sounds { NSSound(named: "Tink")?.play() }
            hud.show("● 録音中")
            updateUI()
        } catch {
            log("録音を始められない: \(error.localizedDescription)")
            hud.show("録音を始められませんでした", for: 3)
        }
    }

    private func stopRecording(cancel: Bool) {
        guard let current = recorder, let url = recordingURL else { return }
        let duration = current.currentTime
        current.stop()
        recorder = nil
        recordingURL = nil
        if cancel || duration < 0.4 {
            try? FileManager.default.removeItem(at: url)
            if pending == 0 { hud.hide() } else { hud.show("処理中…") }
            updateUI()
            return
        }
        if config.sounds { NSSound(named: "Pop")?.play() }
        pending += 1
        hud.show("認識中…")
        updateUI()
        let snapshot = config
        // 直列のキューなので、処理中に次を話しても話した順に貼られる。
        pipeline.async { [weak self] in self?.process(url, snapshot) }
    }

    // MARK: 認識 → 補正 → 貼り付け

    private func process(_ wav: URL, _ config: Config) {
        var message = "入力しました"
        var seconds = 1.0
        var text: String?
        defer {
            try? FileManager.default.removeItem(at: wav)
            DispatchQueue.main.async {
                self.pending -= 1
                if let text { self.deliver(text, message: message, seconds: seconds) } else { self.show(message, for: seconds) }
                self.updateUI()
            }
        }

        let vocabulary = loadVocabulary()
        guard let raw = transcribe(wav, config, vocabulary: vocabulary) else {
            message = "音声認識に失敗しました（メニューの「設定ファイルを開く」でパスを確認）"
            seconds = 4
            return
        }
        guard !raw.isEmpty, !isNoise(raw) else {
            message = "聞き取れませんでした"
            seconds = 2
            return
        }
        guard config.correct else {
            text = raw
            return
        }
        DispatchQueue.main.async { self.show("補正中…", for: nil) }
        if let fixed = correct(raw, config, vocabulary: vocabulary) {
            if fixed.isEmpty {
                message = "入力する内容がありませんでした"
                seconds = 2
            } else {
                text = fixed
            }
        } else {
            text = raw
            message = "補正できなかったので、認識結果のまま入力しました"
            seconds = 3
        }
    }

    /// 録音中は「録音中」の表示を上書きしない。
    private func show(_ message: String, for seconds: Double?) {
        guard recorder == nil else { return }
        if seconds != nil, pending > 0 {
            hud.show("処理中…")
        } else {
            hud.show(message, for: seconds)
        }
    }

    private func deliver(_ text: String, message: String, seconds: Double) {
        lastResult = text
        let pasteboard = NSPasteboard.general
        guard AXIsProcessTrusted() else {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            show("クリップボードに入れました（⌘V で貼り付け）", for: 3)
            return
        }
        // 貼り付けのあいだだけクリップボードを借り、終わったら元の中身に戻す。
        if config.restoreClipboard {
            if restoreWork != nil {
                restoreWork?.cancel()
            } else {
                savedClipboard = pasteboard.pasteboardItems?.map { item in
                    var contents: [NSPasteboard.PasteboardType: Data] = [:]
                    for type in item.types { if let data = item.data(forType: type) { contents[type] = data } }
                    return contents
                }
            }
        }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        ignoreKeysUntil = Date().addingTimeInterval(0.4)
        let source = CGEventSource(stateID: .combinedSessionState)
        let keyV: CGKeyCode = 9
        let down = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: keyV, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)

        if config.restoreClipboard {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.restoreWork = nil
                guard let saved = self.savedClipboard else { return }
                self.savedClipboard = nil
                pasteboard.clearContents()
                let items = saved.map { contents -> NSPasteboardItem in
                    let item = NSPasteboardItem()
                    for (type, data) in contents { item.setData(data, forType: type) }
                    return item
                }
                if !items.isEmpty { pasteboard.writeObjects(items) }
            }
            restoreWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
        }
        show(message, for: seconds)
    }

    // MARK: メニュー

    private func updateUI() {
        let symbol = recorder != nil ? "record.circle.fill" : (pending > 0 ? "ellipsis.circle" : "mic")
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "音声入力")
        image?.isTemplate = true
        statusItem.button?.image = image
        if image == nil { statusItem.button?.title = "🎙" }

        let menu = NSMenu()
        let state: String
        if recorder != nil {
            state = "録音中"
        } else if pending > 0 {
            state = "処理中（\(pending) 件）"
        } else if AXIsProcessTrusted() {
            state = "待機中 — \(hotkey.label) を押している間だけ録音"
        } else {
            state = "アクセシビリティの許可待ち（ホットキーと貼り付けに必要）"
        }
        let header = NSMenuItem(title: state, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        menu.addItem(item(recorder != nil ? "録音を止めて入力する" : "録音を始める", #selector(toggleRecording)))
        let correctItem = item("Claude で補正する", #selector(toggleCorrect))
        correctItem.state = config.correct ? .on : .off
        menu.addItem(correctItem)
        let copyItem = item("直前の結果をコピー", #selector(copyLast))
        copyItem.isEnabled = !lastResult.isEmpty
        menu.addItem(copyItem)
        menu.addItem(.separator())

        menu.addItem(item("用語辞書を開く", #selector(openDictionary)))
        menu.addItem(item("補正プロンプトを開く", #selector(openPrompt)))
        menu.addItem(item("設定ファイルを開く", #selector(openConfig)))
        menu.addItem(item("設定を読み直す", #selector(reloadConfig)))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "終了", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: action, keyEquivalent: "")
        menuItem.target = self
        return menuItem
    }

    @objc private func toggleRecording() {
        if recorder != nil { stopRecording(cancel: false) } else { startRecording(byHotkey: false) }
    }

    @objc private func toggleCorrect() {
        config.correct.toggle()
        saveConfig(config)
        updateUI()
    }

    @objc private func copyLast() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lastResult, forType: .string)
    }

    @objc private func openDictionary() { openInEditor(Paths.dictionary) }
    @objc private func openPrompt() { openInEditor(Paths.prompt) }
    @objc private func openConfig() { openInEditor(Paths.config) }

    private func openInEditor(_ url: URL) {
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func reloadConfig() {
        config = loadConfig()
        updateUI()
        hud.show("設定を読み直しました", for: 1.5)
    }
}

// MARK: - 起動

// `VoiceInput --selftest 音声.wav` は、画面を出さずに 認識 → 補正 だけを実行して結果を表示する。
if let index = CommandLine.arguments.firstIndex(of: "--selftest"), CommandLine.arguments.count > index + 1 {
    ensureSupportFiles()
    let config = loadConfig()
    let vocabulary = loadVocabulary()
    let wav = URL(fileURLWithPath: CommandLine.arguments[index + 1])
    var started = Date()
    guard let raw = transcribe(wav, config, vocabulary: vocabulary) else {
        print("認識に失敗（whisperPath / modelPath を確認）: \(Paths.config.path)")
        exit(1)
    }
    print(String(format: "認識 (%.1f 秒): %@", Date().timeIntervalSince(started), raw))
    started = Date()
    guard let fixed = correct(raw, config, vocabulary: vocabulary) else {
        print("補正に失敗（claudePath を確認）: \(Paths.config.path)")
        exit(2)
    }
    print(String(format: "補正 (%.1f 秒): %@", Date().timeIntervalSince(started), fixed))
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
