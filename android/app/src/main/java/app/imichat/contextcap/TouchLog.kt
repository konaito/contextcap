package app.imichat.contextcap

import java.io.File
import java.util.Date

/// 指が画面に触れた回数を、撮影の tick ごとにまとめて日付ごとの JSONL に残す。
///
/// 画面が動いていても人が操作しているとは限らない（X のショートや YouTube は手を離しても進む）。
/// スクリーンタイムを「触っていた時間」で数えるための記録。**座標も、何に触れたかも残さない。**
/// 数えるのは「指が下りた回数」（1 本目の指が触れた瞬間。スワイプ 1 回は 1 回）だけ。
///
/// 行の形:
///
///     {"t":"HHmmss_SSS","n":3}                       … 前の tick からこの tick までに 3 回触れた
///     {"t":"HHmmss_SSS","n":0}                       … 触れていない（60 秒に 1 回の生存の印）
///     {"t":"HHmmss_SSS","state":"on"}                … 数え始めた
///     {"t":"HHmmss_SSS","state":"off","reason":"screen_off"}
///
/// **行数を抑えるため、毎 tick は書かない。** 触れた tick と、触れない間の 60 秒に 1 回だけ書く。
/// `apps.jsonl` が切り替わった時だけ書くのと同じ考え方。
///
/// 「触っていない」と「数えていない」を分けるため、数えていない間は `off` を書いて
/// 理由を残す（画面 OFF・一時停止・撮影しないアプリ・サービス停止）。読む側は
/// 「`on` から `off` までの間で、直前の行から 70 秒以内」を数えていた時間とする。
/// sub による自動 OFF やプロセスの強制終了では `off` が書かれないことがあるが、
/// 行が途絶えた所で数えていない扱いになる。日付が変わったら新しい日のファイルに `on` を書き直す。
///
/// 書く値は時刻と回数と固定の理由名だけなので、JSON は組み立てで足りる
/// （`org.json` を使うと JVM unit test から検証できなくなる。`BlackoutLog` と同じ）。
///
/// スレッド: すべてメインスレッドから呼ぶ。ファイルへの追記は `append` に任せる。
class TouchLog(
    private val root: File,
    private val append: (File, String) -> Unit = { file, line -> file.appendText(line) },
) {
    private var observing = false
    private var pending = 0
    private var lastWrittenAt: Long? = null
    private var lastDay: String? = null

    val isObserving: Boolean get() = observing

    /// 指が下りた。数えていない間は捨てる
    fun touched() {
        if (observing) pending++
    }

    fun start(date: Date) {
        if (observing) return
        observing = true
        pending = 0
        lastWrittenAt = null
        lastDay = CaptureFile.dayDirName(date)
        write(date, stateLine(CaptureFile.timeStem(date), on = true, reason = null))
    }

    /// 数えるのをやめる。まだ書いていない回数は捨てる（どの tick に属するか決められないため）
    fun stop(date: Date, reason: String) {
        if (!observing) return
        observing = false
        pending = 0
        write(date, stateLine(CaptureFile.timeStem(date), on = false, reason = reason))
    }

    /// 撮影の tick ごとに呼ぶ
    fun tick(date: Date) {
        if (!observing) return
        val now = date.time
        val day = CaptureFile.dayDirName(date)
        val stem = CaptureFile.timeStem(date)
        val dayRolled = lastDay != null && lastDay != day
        val heartbeatDue = lastWrittenAt?.let { now - it >= HEARTBEAT_MS } ?: true
        if (pending == 0 && !heartbeatDue && !dayRolled) return

        if (dayRolled) write(date, stateLine(stem, on = true, reason = null))
        write(date, """{"t":"$stem","n":$pending}""")
        pending = 0
        lastWrittenAt = now
        lastDay = day
    }

    private fun write(date: Date, line: String) {
        val dayDir = File(root, CaptureFile.dayDirName(date))
        runCatching {
            dayDir.mkdirs()
            append(File(dayDir, FILE_NAME), line + "\n")
        }
    }

    private fun stateLine(stem: String, on: Boolean, reason: String?): String {
        val state = if (on) "on" else "off"
        return if (reason == null) {
            """{"t":"$stem","state":"$state"}"""
        } else {
            """{"t":"$stem","state":"$state","reason":"$reason"}"""
        }
    }

    companion object {
        const val FILE_NAME = "touches.jsonl"

        /// 触れない間に書く間隔。読む側はこれに撮影間隔を足した 70 秒で途絶えを判定する
        const val HEARTBEAT_MS = 60_000L

        const val REASON_SCREEN_OFF = "screen_off"
        const val REASON_PAUSED = "paused"
        const val REASON_EXCLUDED = "excluded"
        const val REASON_SERVICE_STOP = "service_stop"
    }
}
