// 過去の不具合: 分割画面の最上段の行が左右のペインでつながる（macOS、d60ef12 / PR #22）
//
// 原本（imichat2b#316）の「破片をつなぐか」の判定は、縦の境目が行の上下両方へ 1 行分延びていることを
// 求めた。ghostty の境目はペインの最上段の行のすぐ上から始まるので、最上段の左右の破片が 1 行に
// つながり、その行が verticalCut を止めて、ペインの行が交互に並ぶ形に戻った。片側で足りるようにした。
import CoreGraphics
import Foundation
import PropertyBased
import Testing
@testable import ContextCap

/// ghostty の分割画面と同じ色の合成画像。背景 #282c34、境目は 2px の (25,26,33)。
/// `dividerTop` は画像の上端からの距離で、そこから下にだけ境目を描く
private func splitScreen(width: Int, height: Int, dividerX: Int, dividerTop: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.setFillColor(red: 40 / 255, green: 44 / 255, blue: 52 / 255, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.setFillColor(red: 25 / 255, green: 26 / 255, blue: 33 / 255, alpha: 1)
    // CGContext の原点は左下
    ctx.fill(CGRect(x: dividerX, y: 0, width: 2, height: height - dividerTop))
    return ctx.makeImage()!
}

@Suite struct OCRLayoutPaneTopPropertyTests {

    /// 境目の左右にある同じ高さの破片は、境目がその行のすぐ上から始まっていても 1 行につながない
    @Test func piecesAcrossADividerAreNeverJoined() async {
        await propertyCheck(
            count: 150,
            input: Gen.int(in: 400...800),   // 幅
            Gen.int(in: 0...60),             // 境目の上端（画像の上から）
            Gen.int(in: 2...40),             // 行の上端が境目の上端からどれだけ下か
            Gen.int(in: 0...1000)            // 境目の位置と破片の幅を決める種
        ) { width, dividerTop, rowOffset, seed in
            let height = 240
            let dividerX = 150 + seed % (width - 300)
            let rowY = CGFloat(dividerTop + rowOffset)
            let leftStart = CGFloat(10 + seed % 40)
            let leftEnd = CGFloat(dividerX - 10 - seed % 20)
            let rightStart = CGFloat(dividerX + 12 + seed % 20)
            let rightEnd = CGFloat(width - 10 - seed % 30)
            let borders = BorderMap(image: splitScreen(width: width, height: height,
                                                       dividerX: dividerX, dividerTop: dividerTop))!
            let pieces = [
                Line(text: "left", rect: CGRect(x: leftStart, y: rowY, width: leftEnd - leftStart, height: 16)),
                Line(text: "right", rect: CGRect(x: rightStart, y: rowY, width: rightEnd - rightStart, height: 16)),
            ]
            let joined = joinRows(pieces, borders: borders)
            #expect(joined.count == 2,
                    "width=\(width) dividerX=\(dividerX) dividerTop=\(dividerTop) rowY=\(rowY) → \(joined.map(\.text))")
        }
    }
}
