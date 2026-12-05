// 過去の不具合: 一時停止してもキー記録が止まらなかった（macOS）
//
// 6fb590b（PR #11）: メニューの「一時停止」は撮影だけを止め、キー記録は一時停止中も全部のキー入力を
//   記録し続けていた。メニューも「キー記録: アクセシビリティ権限が必要」と出し、許可の案内まで出していた。
//   一時停止と再開で両方を止めて動かし、表示は「一時停止中」にした。判定は RecordingToggle にある。
//
// 本物の CaptureManager と KeyLog は作らない。start() が画面収録とアクセシビリティの許可を確かめ、
// 許可のダイアログを出すため。代わりに、2 つの状態を写したモデルに RecordingToggle の操作を当てる。
import Foundation
import PropertyBased
import Testing
@testable import ContextCap

/// CaptureManager と KeyLog の状態だけを写したモデル
private struct Recorder {
    var screenPermission: Bool
    var accessibilityPermission: Bool
    var capture: CaptureManager.State = .paused
    /// keyLog.start() の後で stop() されていない。権限が無い間は KeyLog が再試行を続け、許可されると記録を始める
    var keyLogStarted = false
    var keyLogActive: Bool { keyLogStarted && accessibilityPermission }

    /// CaptureManager.start(): 画面収録の許可が無ければ noPermission
    mutating func startCapture() { capture = screenPermission ? .running : .noPermission }

    mutating func apply(_ step: RecordingToggle.Step) {
        switch step {
        case .pauseCapture: capture = .paused
        case .startCapture: startCapture()
        case .stopKeyLog: keyLogStarted = false
        case .startKeyLog: keyLogStarted = true
        }
    }

    /// AppDelegate.togglePause
    mutating func toggle() {
        for step in RecordingToggle.steps(for: capture) { apply(step) }
    }
}

/// 0 = 一時停止か再開を押す、1 = 画面収録の許可を切り替える、2 = アクセシビリティの許可を切り替える
private let events = Gen.int(in: 0...2).array(of: 0...40)

/// 起動時（AppDelegate.applicationDidFinishLaunching）と同じく、撮影とキー記録を両方動かしてから events を当てる。
/// 一時停止か再開を押した直後ごとに check を呼ぶ
private func run(_ events: [Int], screen: Bool, accessibility: Bool, check: (Recorder, Int) -> Void) {
    var r = Recorder(screenPermission: screen, accessibilityPermission: accessibility)
    r.startCapture()
    r.keyLogStarted = true
    for (i, e) in events.enumerated() {
        switch e {
        case 0:
            r.toggle()
            check(r, i)
        case 1: r.screenPermission.toggle()
        default: r.accessibilityPermission.toggle()
        }
    }
}

@Suite struct RecordingTogglePropertyTests {

    /// 6fb590b: 一時停止を押した後、撮影が paused ならキー記録も止まっている。
    /// 権限が無くて再試行している最中のキー記録も止める（後で許可されても記録を始めない）。
    /// 再開を押して撮影が running になれば、キー記録も動かす
    @Test func pauseStopsKeyLoggingAndResumeRestartsIt() async {
        await propertyCheck(count: 500, input: events, Gen.bool(), Gen.bool()) { events, screen, accessibility in
            run(events, screen: screen, accessibility: accessibility) { r, i in
                if r.capture == .paused {
                    #expect(!r.keyLogStarted, "一時停止の後でキー記録が動いている index=\(i) events=\(events)")
                    #expect(!r.keyLogActive)
                } else {
                    #expect(r.keyLogStarted, "再開の後でキー記録が止まっている index=\(i) state=\(r.capture)")
                }
            }
        }
    }

    /// 6fb590b: 一時停止中のメニューは「キー記録: 一時停止中」で、アクセシビリティの許可の案内を出さない。
    /// 一時停止していないのにキー記録が動いていなければ、権限が必要と出して案内する
    @Test func pausedMenuSaysPausedAndDoesNotAskForPermission() async {
        await propertyCheck(count: 500, input: events, Gen.bool(), Gen.bool()) { events, screen, accessibility in
            run(events, screen: screen, accessibility: accessibility) { r, i in
                let text = RecordingToggle.keyLogStatusText(keyLogActive: r.keyLogActive, captureState: r.capture)
                let asks = RecordingToggle.showsKeyLogPermissionItem(keyLogActive: r.keyLogActive, captureState: r.capture)
                if r.keyLogActive {
                    #expect(text == "有効")
                    #expect(!asks)
                } else if r.capture == .paused {
                    #expect(text == "一時停止中", "index=\(i) events=\(events)")
                    #expect(!asks, "一時停止中に権限の案内を出した index=\(i)")
                } else {
                    #expect(text == "アクセシビリティ権限が必要")
                    #expect(asks)
                }
            }
        }
    }
}
