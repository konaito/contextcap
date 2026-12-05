// 8d3bade: 「直近の最後の RESUMED」を前面としていたため、ホームへのスワイプを途中でやめると
// ランチャーの RESUMED/PAUSED だけが入り、決済アプリが前面のまま ContextCap を ON に戻した（25 時間停止）。
// 3f808a5: STOPPED で一律に外していたため、A1 PAUSED → A2 RESUMED → A1 STOPPED（同じクラスの別インスタンス）で A2 まで外れた。
package app.imichat.contextcap.sub.property

import app.imichat.contextcap.sub.ResumedActivities
import app.imichat.contextcap.sub.ResumedActivities.Event
import app.imichat.contextcap.sub.ResumedActivities.Type
import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.bind
import io.kotest.property.arbitrary.enum
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.list
import io.kotest.property.checkAll
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals

/**
 * インスタンス ID つきの Activity のモデルから UsageStats のイベント列を作り、
 * ResumedActivities が前面とみなす集合を、インスタンス単位の正解（RESUMED のまま残るもの）と比べる。
 *
 * モデルが守る順序（実機の UsageStats の並び。ResumedActivities の前提でもある）:
 * - 1 つのインスタンスは RESUMED → PAUSED → STOPPED の順。PAUSED から RESUMED に戻ることはある
 * - PAUSED から STOPPED までは 10 秒以内（`PAUSE_STOP_WINDOW_MS`）
 * - 時刻は全体で狭義単調増加（同じ時刻・同じ内容のイベントは ResumedActivities が 1 回しか適用しない）
 * - PAUSED を経ない STOPPED は作らない。実機には 10 日で 73 件ある。2026-12-05 にこのモデルへ足して流すと、
 *   今のコードでも落ちた。ランチャーの途中のスワイプで STOPPED の来ない PAUSED が残り、10 秒以内に同じクラスの
 *   別インスタンスが PAUSED を経ずに STOPPED になると、その STOPPED が残った PAUSED の後始末とみなされ、
 *   RESUMED が 1 つ残ったままになる（モデル上の話で、実機で起きるかは確かめていない）
 *
 * 問い合わせは ForegroundApp.poll と同じく、前回の終わりから `DEFAULT_OVERLAP_MS` 重ねて読み、
 * 読むたびに prune する。重なりで同じイベントが 2 回届いても結果が変わらないことも同時に見ている。
 */
class ResumedActivitiesModelProperty {

    private val pay = "jp.ne.paypay.android.app"
    private val launcher = "com.google.android.apps.nexuslauncher"
    private val apps = listOf(pay, "com.twitter.android", "com.instagram.android", "com.android.settings")
    private val classes = listOf("MainActivity", "DetailActivity")
    private val sensitive = setOf(pay)

    private enum class Kind { LAUNCH, SAME_CLASS, PARTIAL_SWIPE, BACK, HOME, SPLIT, POLL }

    private data class Cmd(val kind: Kind, val a: Int, val b: Int, val gap: Int)

    private val commands = Arb.list(
        Arb.bind(Arb.enum<Kind>(), Arb.int(0, 99), Arb.int(0, 99), Arb.int(1, 4_000), ::Cmd),
        1..60,
    )

    @Test
    fun `前面とみなす集合がインスタンス単位の正解と一致する`() = runBlocking<Unit> {
        checkAll(PropTestConfig(iterations = 2_000), commands) { cmds ->
            val scenario = Simulator(cmds).run()
            val judge = judge()
            var prevPoll = Long.MIN_VALUE
            for (poll in scenario.polls) {
                val from = if (prevPoll == Long.MIN_VALUE) Long.MIN_VALUE else prevPoll - ResumedActivities.DEFAULT_OVERLAP_MS
                scenario.events.filter { it.time in from..poll.time }.forEach(judge::feed)
                judge.endPoll()
                prevPoll = poll.time
                judge.packages()?.let { assertEquals(poll.truth, it, "t=${poll.time} の前面の集合\n${scenario.describe()}") }
                assertEquals(
                    poll.truth.any { it in sensitive },
                    judge.sensitiveInFront(sensitive),
                    "t=${poll.time} に決済アプリが前面か\n${scenario.describe()}",
                )
            }
        }
    }

    /** 試験する判定。直す前の判定と差し替えて落ちることを確かめるために口を分けてある */
    private fun judge(): Judge = CurrentJudge()

    private interface Judge {
        fun feed(e: Event)
        fun endPoll()

        /** 前面とみなす集合。集合を持たない判定は null */
        fun packages(): Set<String>?
        fun sensitiveInFront(sensitive: Set<String>): Boolean
    }

    private class CurrentJudge : Judge {
        private val state = ResumedActivities()
        override fun feed(e: Event) = state.apply(e)
        override fun endPoll() = state.prune()
        override fun packages(): Set<String> = state.resumedPackages()
        override fun sensitiveInFront(sensitive: Set<String>) = state.anyResumed(sensitive)
    }

    /**
     * 8d3bade の前の判定の再現（当時のコードは ForegroundApp.current と GuardianService.step）。
     * 直近 10 秒の最後の ACTIVITY_RESUMED を前面とし、取れなければ前回の判断のまま（step が return する）。
     * 1 秒ごとに問い合わせていたので、実質「最後に RESUMED になったパッケージ」になる。
     * 重なりで同じイベントが 2 回届いても、最後の RESUMED は変わらない。
     */
    @Suppress("unused")
    private class LegacyLastResumedJudge : Judge {
        private var last: String? = null
        override fun feed(e: Event) {
            if (e.type == Type.RESUMED) last = e.pkg
        }
        override fun endPoll() = Unit
        override fun packages(): Set<String>? = null
        override fun sensitiveInFront(sensitive: Set<String>) = last in sensitive
    }

    private data class Poll(val time: Long, val truth: Set<String>)

    private data class Scenario(val events: List<Event>, val polls: List<Poll>, val log: List<String>) {
        fun describe(): String = log.joinToString("\n")
    }

    private enum class State { RESUMED, PAUSED, STOPPED }

    private class Instance(val id: Int, val pkg: String, val cls: String) {
        var state = State.STOPPED
        var pausedAt = Long.MIN_VALUE
        override fun toString() = "#$id $pkg/$cls"
    }

    /** コマンド列を、順序の約束を守ったイベント列に直す */
    private inner class Simulator(private val cmds: List<Cmd>) {
        private val events = ArrayList<Event>()
        private val polls = ArrayList<Poll>()
        private val log = ArrayList<String>()
        private val stack = ArrayList<Instance>()
        private val pendingStops = ArrayList<Pair<Instance, Long>>()
        private var nextId = 0
        private var clock = 1_000_000L
        private var launcherInstance: Instance? = null

        fun run(): Scenario {
            cmds.forEachIndexed { index, cmd -> step(index, cmd) }
            // 積み残しの STOPPED を全部出してから最後に 1 回読む
            advance(PAUSE_STOP + 1)
            poll()
            return Scenario(events, polls, log)
        }

        private fun newInstance(pkg: String, cls: String) = Instance(nextId++, pkg, cls)

        private fun launcher(): Instance = launcherInstance ?: newInstance(launcher, "NexusLauncherActivity").also { launcherInstance = it }

        private fun step(index: Int, cmd: Cmd) {
            advance(cmd.gap.toLong())
            val delay = 1L + (cmd.a * 131L + cmd.b * 17L + cmd.gap + index) % (PAUSE_STOP - 1_000)
            val top = stack.lastOrNull()
            log += "${cmd.kind} a=${cmd.a} b=${cmd.b} gap=${cmd.gap} top=$top"
            when (cmd.kind) {
                Kind.LAUNCH, Kind.SPLIT -> {
                    val n = newInstance(apps[cmd.a % apps.size], classes[cmd.b % classes.size])
                    // SPLIT は分割画面: 手前を PAUSED にせずに並べる（Android 10 以降は両方 RESUMED）
                    if (cmd.kind == Kind.LAUNCH && top != null) pause(top, stopAfter = delay)
                    resume(n)
                    stack += n
                }
                Kind.SAME_CLASS -> {
                    if (top == null) return
                    // A1 PAUSED → A2 RESUMED → A1 STOPPED
                    pause(top, stopAfter = delay)
                    val n = newInstance(top.pkg, top.cls)
                    resume(n)
                    stack += n
                }
                Kind.PARTIAL_SWIPE -> {
                    val l = launcher()
                    if (top == l) return
                    // ホームへのスワイプを途中でやめた: ランチャーだけが RESUMED → PAUSED。手前のアプリは何も起きない
                    resume(l)
                    advance(1L + cmd.gap % 2_000)
                    pause(l, stopAfter = if (cmd.b % 2 == 0) delay else null)
                }
                Kind.BACK -> {
                    if (stack.size < 2 || top == null) return
                    pause(top, stopAfter = delay)
                    stack.removeAt(stack.lastIndex)
                    resume(stack.last())
                }
                Kind.HOME -> {
                    val l = launcher()
                    if (top == l) return
                    if (top != null) pause(top, stopAfter = delay)
                    stack.remove(l)
                    stack += l
                    resume(l)
                }
                Kind.POLL -> poll()
            }
        }

        private fun emit(type: Type, inst: Instance) {
            clock += 1
            events += Event(clock, type, inst.pkg, inst.cls)
            log += "  $clock $type $inst"
        }

        private fun pause(inst: Instance, stopAfter: Long?) {
            if (inst.state != State.RESUMED) return
            emit(Type.PAUSED, inst)
            inst.state = State.PAUSED
            inst.pausedAt = clock
            if (stopAfter != null) pendingStops += inst to clock + stopAfter
        }

        private fun resume(inst: Instance) {
            if (inst.state == State.RESUMED) return
            // PAUSED から戻るなら、予定していた STOPPED は来ない
            pendingStops.removeAll { it.first === inst }
            emit(Type.RESUMED, inst)
            inst.state = State.RESUMED
        }

        /** 時計を進める。途中で期限の来た STOPPED を期限の順に出す */
        private fun advance(gap: Long) {
            val target = clock + gap
            while (true) {
                val next = pendingStops.minByOrNull { it.second } ?: break
                if (next.second > target) break
                pendingStops.remove(next)
                val (inst, due) = next
                clock = maxOf(clock, due - 1)
                emit(Type.STOPPED, inst)
                inst.state = State.STOPPED
                check(clock - inst.pausedAt <= PAUSE_STOP) { "モデルの誤り: PAUSED から STOPPED まで 10 秒を超えた $inst" }
            }
            clock = maxOf(clock, target)
        }

        private fun poll() {
            val truth = (stack + listOfNotNull(launcherInstance)).filter { it.state == State.RESUMED }.mapTo(HashSet()) { it.pkg }
            polls += Poll(clock, truth)
            log += "  POLL $clock truth=$truth"
        }
    }

    private companion object {
        /// ResumedActivities.PAUSE_STOP_WINDOW_MS と同じ値。3f808a5 の前の版（この定数が無い）に
        /// 差し替えてもコンパイルできるよう、数値で持つ
        const val PAUSE_STOP = 10_000L
    }
}
