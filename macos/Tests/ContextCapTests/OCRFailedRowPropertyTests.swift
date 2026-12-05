// 過去の不具合: OCR に失敗した画像の扱い（macOS）
//
// 98e9ba3（PR #2）: indexedKeys() が shots の全行を返したので、status = failed の画像も
//   「OCR 済み」とみなされ、保持期間を過ぎると消えた。文字も画像も残らない。
// 163efe0（PR #13）: reconcile が failed の行を「読んだ」とみなし、読み直さなかった。
//   スリープ復帰後に Vision が壊れた間の 16,698 枚の文字が欠けたままになった。
import Foundation
import PropertyBased
import Testing
@testable import ContextCap

enum RecordedStatus: String, CaseIterable {
    case ok, empty, failed
    /// ocr.sqlite に行が無い（まだ読んでいない）
    case none
}

private let statusGen = Gen<RecordedStatus>.case
/// 保持期間（3 日）の内側か外側か。境目の前後は Retention が内部で Date() を読むので外す
private let ageHoursGen = Gen<Int?>.element(of: [1, 12, 47, 96, 120, 300, 700]).map { $0! }

@Suite struct OCRFailedRowPropertyTests {

    /// 98e9ba3: 文字が確定していない画像（failed・行なし）は、どれだけ古くても Retention が消さない。
    /// ok / empty の古い画像は消し、保持期間内の画像は消さない
    @Test func retentionKeepsImagesWhoseOCRFailed() async {
        await propertyCheck(count: 60, input: zip(statusGen, ageHoursGen).array(of: 1...25)) { items in
            let tmp = TempDir()
            let now = Date()
            var urls: [URL] = []
            do {
                let store = OCRStore(url: tmp.database)!
                for (i, item) in items.enumerated() {
                    // 同じ名前にならないよう 1 枚ごとに 1.5 秒ずらす
                    let date = now.addingTimeInterval(-Double(item.1) * 3600 - Double(i) * 1.5)
                    let url = writeCapture(root: tmp.captures, date: date)
                    urls.append(url)
                    if item.0 != .none { store.insert(ocrRow(for: url, status: item.0.rawValue)) }
                }
            }

            let indexer = OCRIndexer(databaseURL: tmp.database)
            // アプリと同じく、走査で見つかった jpg の日のキーだけを引く
            _ = await Retention(root: tmp.captures).sweep(indexedKeysFor: { indexer.indexedKeys(days: $0) })

            for (url, item) in zip(urls, items) {
                let textSecured = item.0 == .ok || item.0 == .empty
                let expectDeleted = textSecured && item.1 > 72
                #expect(FileManager.default.fileExists(atPath: url.path) == !expectDeleted,
                        "status=\(item.0) age=\(item.1)h \(url.lastPathComponent)")
            }
        }
    }

    /// 163efe0: 起動時の reconcile は failed の行と行の無い画像を読み直し、ok / empty の行は読み直さない
    @Test func reconcileRetriesFailedRows() async {
        await propertyCheck(count: 40, input: statusGen.array(of: 1...20)) { statuses in
            let tmp = TempDir()
            let now = Date()
            var urls: [URL] = []
            do {
                let store = OCRStore(url: tmp.database)!
                for (i, status) in statuses.enumerated() {
                    let url = writeCapture(root: tmp.captures,
                                           date: now.addingTimeInterval(-Double(i) * 1.5 - 60),
                                           bytes: undecodableJPEG)
                    urls.append(url)
                    // 読み直されたかは err で見分ける。読み直すと "デコード失敗" に書き換わる
                    if status != .none {
                        store.insert(ocrRow(for: url, status: status.rawValue, err: "sentinel"))
                    }
                }
            }

            let indexer = OCRIndexer(databaseURL: tmp.database)
            indexer.reconcile(root: tmp.captures)
            waitForOCRQueue(indexer)

            let rows = try query(tmp.database, "select day || '/' || base, err from frames")
            let errByKey = Dictionary(uniqueKeysWithValues: rows.map { ($0[0]!, $0[1]) })
            for (url, status) in zip(urls, statuses) {
                let key = "\(url.deletingLastPathComponent().lastPathComponent)/\(CaptureFile.baseName(of: url))"
                let reread = status == .failed || status == .none
                #expect(errByKey[key] == (reread ? "デコード失敗" : "sentinel"),
                        "status=\(status) \(key) err=\(String(describing: errByKey[key]))")
            }
        }
    }
}
