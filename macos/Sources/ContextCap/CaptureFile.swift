import Foundation

/// 保存ファイルの命名規約: <root>/YYYY-MM-DD/HHmmss_SSS[.gN].jpg
/// 撮影時刻はファイル属性ではなくパスから解釈する（圧縮・コピーで属性が変わっても不変）。
enum CaptureFile {
    static let dayFormat = "yyyy-MM-dd"
    static let timeFormat = "HHmmss_SSS"

    private static let parser: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "\(dayFormat) \(timeFormat)"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = dayFormat
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = timeFormat
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    /// 日付ディレクトリ名（Kotlin 側 `CaptureFile.dayDirName` と対）
    static func dayDirName(_ date: Date) -> String {
        dayFormatter.string(from: date)
    }

    /// gen 接尾辞を付ける前の基底名（Kotlin 側 `CaptureFile.timeStem` と対）
    static func timeStem(_ date: Date) -> String {
        timeFormatter.string(from: date)
    }

    /// 撮影時刻 date の画像を書く先（`<root>/YYYY-MM-DD/HHmmss_SSS.jpg`）。Kotlin 側 `CaptureFile.saveFile` と対。
    /// 同じ基底名の画像（`.gN` を含む）が既にあれば、空いている名前まで 1 ms ずつ進める。
    /// 名前は現地時刻なので、夏時間の終わりの 1 時間は同じ名前が 2 回出て、後の撮影が先の画像を上書きしていた（#35）。
    /// OCR の同一性は (日, 基底名) なので、世代違いでも同じ基底名は使わない。撮影は直列なので、確かめてから書けば足りる。
    /// `saveSearchLimit` 回進めても空かなければ nil
    static func saveURL(root: URL, date: Date, fileManager: FileManager = .default) -> URL? {
        for step in 0..<saveSearchLimit {
            let d = date.addingTimeInterval(Double(step) / 1000)
            let dir = root.appendingPathComponent(dayDirName(d))
            let base = timeStem(d)
            let taken = ([""] + legacyGenerationSuffixes.map { ".\($0.suffix)" }).contains {
                fileManager.fileExists(atPath: dir.appendingPathComponent("\(base)\($0).jpg").path)
            }
            if !taken { return dir.appendingPathComponent("\(base).jpg") }
        }
        return nil
    }

    /// 1 ms ずつ進める回数の上限（1 秒ぶん）。撮影は 5 秒おきなので、ふつうは 1 回目で空いている
    static let saveSearchLimit = 1000

    /// 過去に段階圧縮していた頃の接尾辞。**新規ファイルには付かない。**
    /// 2026-08-18 に再圧縮を廃止したが、既存アーカイブに .g1 が 24,148 枚残っており、
    /// これを読めないと撮影時刻の解釈と OCR の同一性判定が壊れる。消さないこと。
    /// Kotlin 側 `CaptureFile` / `CompressionRung` とは今後この点だけ非対称になる。
    static let legacyGenerationSuffixes: [(gen: Int, suffix: String)] = [
        (gen: 1, suffix: "g1"), (gen: 2, suffix: "g2"), (gen: 3, suffix: "g3"),
    ]

    /// "162303_273.jpg" → 0, "162303_273.g2.jpg" → 2
    static func generation(of url: URL) -> Int {
        let stem = url.deletingPathExtension().lastPathComponent
        for entry in legacyGenerationSuffixes where stem.hasSuffix(".\(entry.suffix)") {
            return entry.gen
        }
        return 0
    }

    /// gen 接尾辞を除いた基底名（"162303_273.g1" → "162303_273"）
    static func baseName(of url: URL) -> String {
        var stem = url.deletingPathExtension().lastPathComponent
        for entry in legacyGenerationSuffixes where stem.hasSuffix(".\(entry.suffix)") {
            stem.removeLast(entry.suffix.count + 1)
            break
        }
        return stem
    }

    /// 親ディレクトリ名 + 基底名から撮影時刻を解釈する。規約外の名前なら nil
    /// （Kotlin 側 `CaptureFile.captureDateOf` と同じ表で試験している。#36）
    static func captureDate(of url: URL) -> Date? {
        // DateFormatter は桁の足りない数字（2026-1-5）や全角の数字も読むので、先に形を照合する
        guard isCanonical(day: url.deletingLastPathComponent().lastPathComponent,
                          base: baseName(of: url)) else { return nil }
        let day = url.deletingLastPathComponent().lastPathComponent
        return parser.date(from: "\(day) \(baseName(of: url))")
    }

    /// 日付ディレクトリ名が `YYYY-MM-DD`、基底名が `HHmmss_SSS` の形か。数字は ASCII の 0〜9 だけ。
    /// 値の範囲（13 月、24 時など）はパーサが落とす
    static func isCanonical(day: String, base: String) -> Bool {
        matches(day, shape: "0000-00-00") && matches(base, shape: "000000_000")
    }

    /// shape の "0" は ASCII の数字 1 文字、それ以外の文字はその文字そのものに当たる
    private static func matches(_ s: String, shape: String) -> Bool {
        let a = Array(s.utf8), p = Array(shape.utf8)
        guard a.count == p.count else { return false }
        return zip(a, p).allSatisfy { c, q in
            q == UInt8(ascii: "0") ? (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c) : c == q
        }
    }
}
