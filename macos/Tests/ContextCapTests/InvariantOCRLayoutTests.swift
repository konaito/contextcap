// OCRLayout（joinRows → groupLines → readingOrder）の不変条件。docs/invariants.md の Y 節。
// Vision の型が要る split と layoutText は対象外（未確認）。
import CoreGraphics
import Foundation
import PropertyBased
import Testing
@testable import ContextCap

private let words = ["ab", "cd", "あい", "x", "1", "TypeError", "  ", "e f"]

private let lineGen = zip(
    Gen.int(in: 0...(words.count - 1)).map { words[$0] }.array(of: 1...3), Gen.int(in: 0...600), Gen.int(in: 0...400),
    Gen.int(in: 4...300), Gen.int(in: 6...40)
).map { w, x, y, width, height in
    Line(text: w.joined(separator: " "),
         rect: CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(width), height: CGFloat(height)))
}

/// 縦横の境目を引いた合成画面（背景 #282c34、境目は ghostty と同じ暗い 2px）
private func invScreen(vertical: [Int], horizontal: [Int]) -> CGImage {
    let w = 640, h = 440
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(red: 40 / 255, green: 44 / 255, blue: 52 / 255, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setFillColor(red: 25 / 255, green: 26 / 255, blue: 33 / 255, alpha: 1)
    for x in vertical { ctx.fill(CGRect(x: x, y: 0, width: 2, height: h)) }
    for y in horizontal { ctx.fill(CGRect(x: 0, y: h - y - 2, width: w, height: 2)) }
    return ctx.makeImage()!
}

/// 空白以外の文字の多重集合
private func invChars(_ s: some Sequence<String>) -> [Character] {
    s.flatMap { $0.filter { !$0.isWhitespace } }.sorted()
}

@Suite struct InvariantOCRLayoutTests {

    /// Y1: 並べ替えで文字が欠けも増えもしない（空白だけの行は落ちる）。
    /// Y2: 出力の行数は、空白だけでない入力行から joinRows がつないだ行の数と同じ
    @Test func layoutKeepsEveryCharacter() async {
        var runs = 0
        await propertyCheck(count: 120, input: lineGen.array(of: 0...25),
                            Gen.int(in: 0...639).array(of: 0...3), Gen.int(in: 0...439).array(of: 0...2),
                            Gen.bool) { lines, vs, hs, withBorders in
            runs += 1
            let borders = withBorders ? BorderMap(image: invScreen(vertical: vs, horizontal: hs)) : nil
            let joined = joinRows(lines, borders: borders)
            let blocks = readingOrder(groupLines(joined, borders: borders), borders: borders)
            let out = blocks.flatMap { $0.map(\.text) }
            #expect(invChars(out) == invChars(lines.map(\.text)))
            #expect(out.count == joined.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }.count)
            // 保存する本文（layoutText と同じ組み立て）の空でない行の数が lines 列になる
            let text = blocks.map { $0.map(\.text).joined(separator: "\n") }.joined(separator: "\n\n")
            #expect(text.split(separator: "\n", omittingEmptySubsequences: true).count == out.count)
        }
        #expect(runs == 120)
    }

    /// Y3: 画像の外にはみ出した箱や、細すぎる・大きすぎる箱でも落ちない（境目の地図の添字が範囲内）
    @Test func borderQueriesStayInBounds() async {
        let rect = zip(Gen.int(in: -2000...2000), Gen.int(in: -2000...2000),
                       Gen.int(in: 0...3000), Gen.int(in: 0...3000))
            .map { x, y, w, h in CGRect(x: CGFloat(x), y: CGFloat(y), width: CGFloat(w), height: CGFloat(h)) }
        let map = BorderMap(image: invScreen(vertical: [100, 320], horizontal: [200]))!
        var runs = 0
        await propertyCheck(count: 500, input: rect, rect) { a, b in
            runs += 1
            _ = map.separates(a, b)
            _ = map.separates(left: a, right: b)
            _ = map.verticalBorders(through: a)
            _ = map.verticalLine(x0: a.minX, x1: b.maxX, y0: a.minY, y1: b.maxY)
            _ = map.horizontalLine(y0: a.minY, y1: b.maxY, x0: a.minX, x1: b.maxX)
        }
        #expect(runs == 500)
    }
}
