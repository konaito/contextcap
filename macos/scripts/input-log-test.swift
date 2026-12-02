// InputIdleRecorder の「書くかどうか」を確かめる。
// macOS 側にテストターゲットが無いので、対象ソースを直接コンパイルして叩く。
import CoreGraphics
import Foundation

@main
struct InputLogTest {
    static var failures = 0

    static func check(_ ok: Bool, _ name: String) {
        print(ok ? "ok   \(name)" : "FAIL \(name)")
        if !ok { failures += 1 }
    }

    static func main() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }
        var r = InputIdleRecorder()

        check(r.tick(at: at(0), idle: 300, day: "d1", stem: "a") == "{\"t\":\"a\",\"idle\":300.0}",
              "最初の tick は入力が無くても書く")
        check(r.tick(at: at(5), idle: 305, day: "d1", stem: "b") == nil, "入力が無い tick は書かない")
        check(r.tick(at: at(10), idle: 2.34, day: "d1", stem: "c") == "{\"t\":\"c\",\"idle\":2.3}",
              "前の tick の後に入力があれば書く（0.1 秒単位で切り捨て）")
        check(r.tick(at: at(15), idle: 4.9, day: "d1", stem: "d") != nil, "経過 5 秒で idle 4.9 は入力あり")
        check(r.tick(at: at(20), idle: 9.9, day: "d1", stem: "e") == nil, "経過 5 秒で idle 9.9 は入力なし")
        // 最後に書いたのは 15 秒。60 秒経つまで入力が無ければ書かない
        var quiet = 0
        for s in stride(from: 25.0, to: 75.0, by: 5) {
            if r.tick(at: at(s), idle: s - 10.1, day: "d1", stem: "q") != nil { quiet += 1 }
        }
        check(quiet == 0, "入力が無い 60 秒未満は 1 行も書かない")
        check(r.tick(at: at(75), idle: 64.9, day: "d1", stem: "h") != nil, "60 秒経ったら入力が無くても書く")
        check(r.tick(at: at(80), idle: 69.9, day: "d2", stem: "i")
              == "{\"t\":\"i\",\"state\":\"on\"}\n{\"t\":\"i\",\"idle\":69.9}",
              "日付が変わったら on を書き直してから書く")

        // tick が飛んだ（スリープ・撮影の詰まり）後でも、経過より短い idle は入力ありと読む
        var gap = InputIdleRecorder()
        _ = gap.tick(at: at(0), idle: 1, day: "d1", stem: "a")
        check(gap.tick(at: at(600), idle: 30, day: "d1", stem: "b") != nil, "10 分空いても間に入力があれば書く")

        var reset = InputIdleRecorder()
        _ = reset.tick(at: at(0), idle: 1, day: "d1", stem: "a")
        reset.reset()
        check(reset.tick(at: at(5), idle: 100, day: "d1", stem: "b") != nil, "reset の後の最初の tick は書く")

        check(InputIdleRecorder.stateLine(stem: "a", on: true, reason: nil) == "{\"t\":\"a\",\"state\":\"on\"}",
              "on の行")
        check(InputIdleRecorder.stateLine(stem: "a", on: false, reason: "paused")
              == "{\"t\":\"a\",\"state\":\"off\",\"reason\":\"paused\"}", "off の行に理由を書く")
        check(InputIdleRecorder.format(.infinity) == "-1", "読めなかった値は -1")

        let real = { () -> Double in
            guard let any = CGEventType(rawValue: ~0) else { return .infinity }
            return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any)
        }()
        check(real.isFinite && real >= 0, "この Mac で秒数が読める（\(InputIdleRecorder.format(real)) 秒）")

        if failures > 0 {
            print("\(failures) 件失敗")
            exit(1)
        }
        print("全部通った")
    }
}
