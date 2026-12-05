/// メニューの「一時停止」「再開」で、撮影とキー記録をどう止めて動かすかの判定。
/// AppDelegate はここが返す操作を順に実行し、表示もここの結果を出すだけにする。
///
/// 6fb590b（PR #11）より前は撮影だけを止め、キー記録は一時停止中も全部のキー入力を記録し続けていた。
/// メニューも「アクセシビリティ権限が必要」と出していた。
enum RecordingToggle {
    enum Step: Equatable {
        case pauseCapture
        case startCapture
        case stopKeyLog
        case startKeyLog
    }

    /// 一時停止は撮影とキー記録の両方を止める。撮影が running 以外（paused と noPermission）なら両方を動かす
    static func steps(for captureState: CaptureManager.State) -> [Step] {
        if captureState == .running {
            return [.pauseCapture, .stopKeyLog]
        } else {
            return [.startCapture, .startKeyLog]
        }
    }

    /// メニューの「キー記録: 〜」の文言
    static func keyLogStatusText(keyLogActive: Bool, captureState: CaptureManager.State) -> String {
        if keyLogActive { return "有効" }
        if captureState == .paused { return "一時停止中" }
        return "アクセシビリティ権限が必要"
    }

    /// 「キー記録を許可（アクセシビリティ）…」を出すか。一時停止中は止めているだけなので、権限の案内は出さない
    static func showsKeyLogPermissionItem(keyLogActive: Bool, captureState: CaptureManager.State) -> Bool {
        !keyLogActive && captureState != .paused
    }
}
