// 初回コミットより前の修正（直す前のコードは git に無い。CLAUDE.md と android/README.md の記述から起こした）:
// TYPE_WINDOW_STATE_CHANGED のパッケージ名をそのまま前面にすると、通知シェードとキーボードは開いたときだけ
// イベントが来るので com.android.systemui に張り付き、実機 7 日分で 37%（9,483 枚）が誤帰属した。
package app.imichat.contextcap.property

import app.imichat.contextcap.OverlayPackages
import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.boolean
import io.kotest.property.arbitrary.choice
import io.kotest.property.arbitrary.element
import io.kotest.property.arbitrary.flatMap
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.list
import io.kotest.property.arbitrary.map
import io.kotest.property.checkAll
import kotlinx.coroutines.runBlocking
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/**
 * 前面アプリを持つのは CaptureService.onAccessibilityEvent で、Service は JVM unit test で動かせない。
 * CaptureService はイベント 1 件ごとに [OverlayPackages.nextForeground] で前面を決めるので、
 * 試験はそれをイベントの列に順に当てて性質を確かめる。
 */
class OverlayPackagesProperty {

    private val launcher = "com.google.android.apps.nexuslauncher"
    private val apps = listOf(launcher, "com.google.android.youtube", "com.twitter.android", "app.imichat.contextcap", "jp.ne.paypay.android.app")

    /// イベント 1 件。overlay は生成した側が付けたラベル（正解はこのラベルから作る）
    private data class WindowEvent(val pkg: String, val overlay: Boolean)

    /// 機種ごとに違う IME の集合を生成する（必ず 1 つは入れる。空集合の場合は別の試験で見る）
    private val imes: Arb<Set<String>> = Arb.list(Arb.int(0, 30), 1..3).map { ns ->
        ns.mapTo(HashSet()) { if (it == 0) "com.google.android.inputmethod.latin" else "com.example.keyboard$it" }
    }

    private fun events(imes: Set<String>): Arb<List<WindowEvent>> = Arb.list(
        Arb.choice(
            Arb.element(apps).map { WindowEvent(it, overlay = false) },
            // 通知シェード・ステータスバー・音量・ロック画面と、Pixel の画面制御
            Arb.element(OverlayPackages.SYSTEM_UI, "com.android.pixeldisplayservice").map { WindowEvent(it, overlay = true) },
            Arb.element(imes.toList()).map { WindowEvent(it, overlay = true) },
        ),
        0..50,
    )

    /// CaptureService.onAccessibilityEvent がイベントを受けるたびに前面を更新するのと同じ順で当てる
    private fun fold(events: List<WindowEvent>, imes: Set<String>, initial: String?): String? =
        events.fold(initial) { fg, e -> OverlayPackages.nextForeground(fg, e.pkg, imes) }

    @Test
    fun `シェードやキーボードが開くイベントを混ぜても、前面は最後のアプリのまま`() = runBlocking<Unit> {
        checkAll(PropTestConfig(iterations = 1_000), imes.flatMap { set -> events(set).map { set to it } }, Arb.boolean()) { (imeSet, evs), startWithApp ->
            val initial = if (startWithApp) apps[1] else null
            val expected = evs.lastOrNull { !it.overlay }?.pkg ?: initial
            assertEquals(expected, fold(evs, imeSet, initial), "IME=$imeSet events=$evs")
        }
    }

    @Test
    fun `ランチャーと自分自身はどの IME の集合でもオーバーレイ扱いにしない`() = runBlocking<Unit> {
        checkAll(PropTestConfig(iterations = 200), imes, Arb.boolean()) { imeSet, empty ->
            val set = if (empty) emptySet() else imeSet
            assertFalse(OverlayPackages.isOverlay(launcher, set))
            assertFalse(OverlayPackages.isOverlay("app.imichat.contextcap", set))
            // IME の一覧が取れなくても systemui だけは必ず除く
            assertTrue(OverlayPackages.isOverlay(OverlayPackages.SYSTEM_UI, set))
        }
    }
}
