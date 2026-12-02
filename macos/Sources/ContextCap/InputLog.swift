import CoreGraphics
import Foundation

/// **最後の入力（キー・マウス・トラックパッド）からの秒数**を日付ごとの JSONL に残す。
///
/// 画面が動いていても人が操作しているとは限らない（動画を流しているだけ、離席している）。
/// スクリーンタイムを「操作していた時間」で数えるために、撮影の tick ごとに
/// `CGEventSource.secondsSinceLastEventType` を読む。**追加の許可は要らない**
/// （画面収録・アクセシビリティ・入力監視のどれも無い実行ファイルで値が返ることを確かめた）。
/// 読むのは秒数だけで、どのキーか・どこを押したかは取らない。
///
/// 置き場所は `ocr.sqlite` の `frames` ではなく `~/ContextCap/<day>/input.jsonl`。
/// - `frames` は OCR した画像 1 枚ごとの行で、捨てた黒画面や撮影に失敗した tick には行が無い。
///   入力は撮影の成否と関係なく読める
/// - `ocr.sqlite` のスキーマは `scripts/ocr-extract.swift` と共有していて、列を足すと移行が要る
/// - `gaps.jsonl` / `blackouts.jsonl` / `keys.jsonl` と同じ置き方なら、`Retention`（`.jpg` しか
///   消さない）にも触られず、Android の `touches.jsonl` と同じ読み方ができる
///
/// 行の形:
///
///     {"t":"HHmmss_SSS","idle":1.3}         … tick の時点で最後の入力から 1.3 秒
///     {"t":"HHmmss_SSS","state":"on"}       … 記録を始めた（起動・一時停止からの再開）
///     {"t":"HHmmss_SSS","state":"off","reason":"paused"}
///
/// **行数を抑えるため、毎 tick は書かない。** 前の tick から入力があった時（`idle` が前の tick
/// からの経過より短い）だけ書き、入力が無い間は 60 秒に 1 回だけ書く。書かなかった tick の
/// 秒数は「直前の行の idle + 経過時間」で復元できる（入力が無かったので伸び続けるだけ）。
/// 読む側は「`on` から `off` までの間で、直前の行から 70 秒以内」を観測できていた時間とする。
/// 落ちて `off` が書かれなかった場合も、行が途絶えた所で観測が切れる。
/// 日付が変わったら新しい日のファイルに `on` を書き直す。
@MainActor
final class InputLog {
    static let fileName = "input.jsonl"

    private let root: URL
    private var recorder = InputIdleRecorder()

    init(root: URL) {
        self.root = root
    }

    /// いまの「最後の入力からの秒数」。物理的な入力（HID）だけを数える
    static func secondsSinceLastInput() -> Double {
        // kCGAnyInputEventType（~0）。Swift の enum には名前が無いので生の値で作る
        guard let any = CGEventType(rawValue: ~0) else { return .infinity }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any)
    }

    func start(at date: Date = Date()) {
        recorder.reset()
        write(InputIdleRecorder.stateLine(stem: CaptureFile.timeStem(date), on: true, reason: nil), at: date)
    }

    func stop(reason: String, at date: Date = Date()) {
        recorder.reset()
        write(InputIdleRecorder.stateLine(stem: CaptureFile.timeStem(date), on: false, reason: reason), at: date)
    }

    /// 撮影の tick ごとに呼ぶ。撮影の成否とは独立
    func tick(at date: Date = Date()) {
        let idle = Self.secondsSinceLastInput()
        let day = CaptureFile.dayDirName(date)
        guard let line = recorder.tick(at: date, idle: idle, day: day, stem: CaptureFile.timeStem(date)) else {
            return
        }
        write(line, at: date)
    }

    private func write(_ line: String, at date: Date) {
        let dayDir = root.appendingPathComponent(CaptureFile.dayDirName(date))
        try? FileManager.default.createDirectory(at: dayDir, withIntermediateDirectories: true)
        JSONLWriter.append(line + "\n", to: dayDir.appendingPathComponent(Self.fileName))
    }
}

/// 書くかどうかの判断だけ。ファイルにも時計にも触らないので、そのままテストできる
struct InputIdleRecorder {
    /// 入力が無い間に書く間隔
    static let heartbeat: TimeInterval = 60

    private var lastTick: Date?
    private var lastWritten: Date?
    private var lastDay: String?

    mutating func reset() {
        lastTick = nil
        lastWritten = nil
        lastDay = nil
    }

    /// 書く行（日付が変わった時は on の行と 2 行）。書かないなら nil
    mutating func tick(at now: Date, idle: Double, day: String, stem: String) -> String? {
        defer { lastTick = now }
        // 前の tick より後に入力があった。最初の tick は必ず書く（読む側の起点になる）
        let hadInput = lastTick.map { idle < now.timeIntervalSince($0) } ?? true
        let heartbeatDue = lastWritten.map { now.timeIntervalSince($0) >= Self.heartbeat } ?? true
        let dayRolled = lastDay != nil && lastDay != day
        guard hadInput || heartbeatDue || dayRolled else { return nil }
        lastWritten = now
        lastDay = day
        let line = "{\"t\":\"\(stem)\",\"idle\":\(Self.format(idle))}"
        // 日付が変わったら、その日のファイルだけで読めるよう on を書き直す
        return dayRolled ? Self.stateLine(stem: stem, on: true, reason: nil) + "\n" + line : line
    }

    static func stateLine(stem: String, on: Bool, reason: String?) -> String {
        var line = "{\"t\":\"\(stem)\",\"state\":\"\(on ? "on" : "off")\""
        if let reason { line += ",\"reason\":\"\(reason)\"" }
        return line + "}"
    }

    /// 0.1 秒単位。無限大（読めなかった）は -1
    static func format(_ idle: Double) -> String {
        guard idle.isFinite, idle >= 0 else { return "-1" }
        return String(format: "%.1f", (idle * 10).rounded(.down) / 10)
    }
}
