import Foundation
import SQLite3
@testable import ContextCap

/// 試験ごとの一時ディレクトリ。実データ（~/ContextCap、~/ContextCap-analysis）は開かない
final class TempDir {
    let url: URL

    init() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("contextcap-prop-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    var captures: URL { url.appendingPathComponent("captures") }
    var database: URL { url.appendingPathComponent("ocr.sqlite") }
}

/// 保存形式の契約どおりのパス `<root>/YYYY-MM-DD/HHmmss_SSS[.gN].jpg` を作り、中身を書く
@discardableResult
func writeCapture(root: URL, date: Date, gen: Int = 0, bytes: Data = Data([0x00])) -> URL {
    let dir = root.appendingPathComponent(CaptureFile.dayDirName(date))
    try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let stem = CaptureFile.timeStem(date) + (gen > 0 ? ".g\(gen)" : "")
    let url = dir.appendingPathComponent(stem + ".jpg")
    try! bytes.write(to: url)
    return url
}

/// `OCRIndexer.process` と同じ形の行
func ocrRow(for url: URL, status: String, text: String = "", err: String? = nil) -> OCRRow {
    OCRRow(
        day: url.deletingLastPathComponent().lastPathComponent,
        base: CaptureFile.baseName(of: url),
        gen: CaptureFile.generation(of: url),
        ts: (CaptureFile.captureDate(of: url) ?? Date()).timeIntervalSince1970,
        path: url.path, width: 0, height: 0, bytes: 1,
        text: text, lines: text.isEmpty ? 0 : text.split(separator: "\n").count,
        conf: 0, ocrMS: 0, status: status, err: err
    )
}

/// 試験の DB を読むだけの小さな問い合わせ。列はすべて文字列で返す（NULL は nil）
func query(_ dbURL: URL, _ sql: String) throws -> [[String?]] {
    var db: OpaquePointer?
    guard sqlite3_open_v2(dbURL.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
        throw SQLError(message: "open failed")
    }
    defer { sqlite3_close(db) }
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
        throw SQLError(message: String(cString: sqlite3_errmsg(db)))
    }
    defer { sqlite3_finalize(stmt) }
    var rows: [[String?]] = []
    while true {
        let rc = sqlite3_step(stmt)
        if rc == SQLITE_DONE { break }
        guard rc == SQLITE_ROW else { throw SQLError(message: String(cString: sqlite3_errmsg(db))) }
        rows.append((0..<sqlite3_column_count(stmt)).map { i in
            sqlite3_column_text(stmt, i).map { String(cString: $0) }
        })
    }
    return rows
}

struct SQLError: Error, CustomStringConvertible {
    let message: String
    var description: String { message }
}

/// スレッドをまたいで数える（OCRIndexer の onStuck は OCR のキューから呼ばれる）
final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func increment() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

/// OCR のキューに積まれた仕事が全部終わるまで待つ。
/// `indexedKeys(days:)` は同じシリアルキューで `sync` するので、それより前に積まれた仕事
/// （reconcile の走査、そこから積まれる消化）が終わってから返る。消化は reconcile の中から
/// 積まれるので 2 回呼ぶ
func waitForOCRQueue(_ indexer: OCRIndexer) {
    _ = indexer.indexedKeys(days: [])
    _ = indexer.indexedKeys(days: [])
}

/// 画像として読めない中身。`OCRIndexer.process` は Vision に渡す前にデコードで失敗し、
/// status = failed・err = "デコード失敗" を書く。Vision を使わずに OCR の経路を通せる
let undecodableJPEG = Data("not a jpeg".utf8)
