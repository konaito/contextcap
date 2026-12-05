// 過去の不具合（初回コミットより前に直したもの。直す前のコードは git に無い）
//
// - 撮影時刻はファイル属性ではなくパスから読む。再圧縮でファイルが作り直されると属性が変わり、
//   期間の集計と古い順の判定が狂うため（CLAUDE.md「保存形式の契約」）
// - `.gN` 接尾辞のパースを残す。既存アーカイブに .g1 が 24,148 枚あり、読めないと撮影時刻の解釈と
//   OCR の同一性判定が壊れる（CLAUDE.md、CaptureFile.legacyGenerationSuffixes）
import Foundation
import PropertyBased
import Testing
@testable import ContextCap

/// 2020〜2035 年のミリ秒単位の時刻
private let captureMillis = Gen.int(in: 1_577_836_800_000...2_082_758_399_999)

private func millis(_ date: Date) -> Int { Int((date.timeIntervalSince1970 * 1000).rounded()) }

@Suite struct CaptureFilePathPropertyTests {

    /// 任意の時刻・世代・ファイル属性で、撮影時刻・基底名・世代はパスだけから決まる
    @Test func captureDateComesFromThePathNotTheFileAttributes() async {
        await propertyCheck(count: 200, input: captureMillis, Gen.int(in: 0...3), captureMillis) { ms, gen, attrMs in
            let tmp = TempDir()
            let date = Date(timeIntervalSince1970: Double(ms) / 1000)
            let url = writeCapture(root: tmp.captures, date: date, gen: gen)
            let attr = Date(timeIntervalSince1970: Double(attrMs) / 1000)
            try FileManager.default.setAttributes([.creationDate: attr, .modificationDate: attr],
                                                  ofItemAtPath: url.path)

            #expect(CaptureFile.captureDate(of: url).map(millis) == ms, "\(url.lastPathComponent)")
            #expect(CaptureFile.baseName(of: url) == CaptureFile.timeStem(date), "\(url.lastPathComponent)")
            #expect(CaptureFile.generation(of: url) == gen, "\(url.lastPathComponent)")
        }
    }

    /// Retention の「古いか」はパスの時刻で決まる。属性が新しくても古い撮影は消え、
    /// 属性が古くても新しい撮影は残る（OCR 済みのとき）
    @Test func retentionAgesByThePath() async {
        await propertyCheck(count: 40, input: Gen.bool.array(of: 1...12), Gen.int(in: 0...3)) { olds, gen in
            let tmp = TempDir()
            let now = Date()
            var urls: [URL] = []
            do {
                let store = OCRStore(url: tmp.database)!
                for (i, old) in olds.enumerated() {
                    let date = now.addingTimeInterval((old ? -10 : -1) * 86_400 - Double(i) * 1.5)
                    let url = writeCapture(root: tmp.captures, date: date, gen: gen)
                    // 属性はパスと逆にする
                    let attr = now.addingTimeInterval((old ? -1 : -10) * 86_400)
                    try FileManager.default.setAttributes([.creationDate: attr, .modificationDate: attr],
                                                          ofItemAtPath: url.path)
                    store.insert(ocrRow(for: url, status: "ok"))
                    urls.append(url)
                }
            }
            // アプリと同じく、走査で見つかった jpg の日のキーだけを引く
            let indexer = OCRIndexer(databaseURL: tmp.database)
            _ = await Retention(root: tmp.captures).sweep(indexedKeysFor: { indexer.indexedKeys(days: $0) })
            for (url, old) in zip(urls, olds) {
                #expect(FileManager.default.fileExists(atPath: url.path) == !old,
                        "old=\(old) \(url.lastPathComponent)")
            }
        }
    }
}
