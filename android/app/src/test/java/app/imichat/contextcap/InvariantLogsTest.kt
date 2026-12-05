package app.imichat.contextcap

import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.bind
import io.kotest.property.arbitrary.boolean
import io.kotest.property.arbitrary.element
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.list
import io.kotest.property.arbitrary.long
import io.kotest.property.checkAll
import java.io.File
import java.nio.file.Files
import java.util.Date
import java.util.TimeZone
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/// blackouts.jsonl・apps.jsonl の索引・StatsStore の不変条件（docs/invariants.md の L 節と F 節）
class InvariantLogsTest {
    private val original = TimeZone.getDefault()
    private val root: File = Files.createTempDirectory("inv-logs").toFile()

    @AfterTest
    fun cleanup() {
        TimeZone.setDefault(original)
        root.deleteRecursively()
    }

    /// 2026-10-10 00:00 JST
    private val start = 1_791_558_000_000L

    /// L1: 撮影時刻が進む限り、1 日のファイルの中で start と end は交互に並ぶ（同じ状態が 2 行続かない）。
    /// サービスが作り直されて BlackoutLog が新しくなっても同じ（#38）。
    /// L2: end の直前には必ず start がある。ただし日をまたいだ直後のファイルは end で始まりうる
    @Test
    fun `L1 L2 blackouts_jsonl は日ごとに start と end が交互（作り直しを挟んでも）`() = invariantProperty {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Tokyo"))
        var leadingEnd = 0
        var restarts = 0
        checkAll(
            PropTestConfig(iterations = 500),
            Arb.list(
                Arb.bind(Arb.long(1, 6 * 3_600_000L), Arb.boolean(), Arb.int(0, 9)) { gap, black, r -> Triple(gap, black, r == 0) },
                0..60,
            ),
        ) { frames ->
            root.listFiles()?.forEach { it.deleteRecursively() }
            var log = BlackoutLog()
            var t = start
            for ((gap, black, restart) in frames) {
                t += gap
                // 1 割の撮影の前で、サービスが作り直された（メモリの状態が消えた）ことにする
                if (restart) {
                    log = BlackoutLog()
                    restarts++
                }
                val d = Date(t)
                val dir = File(root, CaptureFile.dayDirName(d)).apply { mkdirs() }
                log.record(dir, d, CaptureFile.timeStem(d), black)
            }
            val all = mutableListOf<String>()
            for (dir in root.listFiles()!!.sortedBy { it.name }) {
                val f = File(dir, BlackoutLog.FILE_NAME)
                if (!f.isFile) continue
                val states = f.readLines().map { Regex(""""state":"(\w+)"""").find(it)!!.groupValues[1] }
                assertTrue(states.zipWithNext().all { (a, b) -> a != b }, "${dir.name}: $states")
                if (states.firstOrNull() == "end") leadingEnd++
                all += states
            }
            // 日をまたいでつなげても end が 2 つ続かない（start は日をまたぐと書き直されるので続きうる）
            assertTrue(all.zipWithNext().none { (a, b) -> a == "end" && b == "end" })
            if (all.firstOrNull() != null) assertEquals("start", all.first())
        }
        // 日をまたいだ直後のファイルが end で始まる例に届いていること
        assertTrue(leadingEnd > 0)
        assertTrue(restarts > 1_000, "作り直し: $restarts")
    }

    private val stems = Arb.bind(Arb.int(0, 23), Arb.int(0, 59), Arb.int(0, 59), Arb.int(0, 999)) { h, m, s, ms ->
        "%02d%02d%02d_%03d".format(h, m, s, ms)
    }

    /// L3: packageAt(s) は「s 以前で最も新しい記録」のパッケージ。同じ時刻が並ぶときは後に書いた方
    @Test
    fun `L3 AppUsageIndex は s 以前で最も新しい記録を返す`() = invariantProperty {
        checkAll(
            PropTestConfig(iterations = 3_000),
            Arb.list(Arb.bind(stems, Arb.element("a", "b", "c")) { s, p -> AppUsageIndex.Entry(s, p, null) }, 0..20),
            stems,
        ) { entries, query ->
            val expected = entries.withIndex()
                .filter { it.value.stem <= query }
                .maxWithOrNull(compareBy<IndexedValue<AppUsageIndex.Entry>>({ it.value.stem }, { it.index }))
                ?.value?.packageName
            assertEquals(expected, AppUsageIndex(entries).packageAt(query))
        }
    }

    /// F4: 夏時間の無い TZ では、StatsStore.rescan の最古・最新は全ファイルの撮影時刻の最小・最大と一致する。
    /// rescan は名前の文字列順で最古・最新を選び、パースを 2 回に減らしている（F2 に依存）
    @Test
    fun `F4 StatsStore の最古・最新は撮影時刻の最小・最大`() = invariantProperty {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Tokyo"))
        checkAll(
            PropTestConfig(iterations = 300),
            Arb.list(Arb.long(start - 400L * 86_400_000L, start), 1..30),
        ) { times ->
            root.listFiles()?.forEach { it.deleteRecursively() }
            for (t in times) {
                val d = Date(t)
                File(root, CaptureFile.dayDirName(d)).apply { mkdirs() }
                    .resolve(CaptureFile.timeStem(d) + ".jpg").writeBytes(ByteArray(3))
            }
            val stats = StatsStore(root)
            assertEquals(times.min(), stats.firstDate?.time)
            assertEquals(times.max(), stats.lastDate?.time)
            assertEquals(times.toSet().size, stats.count)
            assertEquals(3L * times.toSet().size, stats.totalBytes)
        }
    }

    /// F4 の反例: 夏時間が終わる時間帯では、名前の文字列順で選んだ最古が本当の最古でない
    @Test
    fun `F4 の反例 夏時間の終わりでは最古を取り違える`() {
        TimeZone.setDefault(TimeZone.getTimeZone("America/New_York"))
        val first = Date(1_793_509_200_000L + 50 * 60_000L)   // 01:50 EDT（05:50Z）
        val second = Date(first.time + 30 * 60_000L)           // 01:20 EST（06:20Z）
        for (d in listOf(first, second)) {
            File(root, CaptureFile.dayDirName(d)).apply { mkdirs() }
                .resolve(CaptureFile.timeStem(d) + ".jpg").writeBytes(ByteArray(3))
        }
        val stats = StatsStore(root)
        // 文字列順の最小は後の撮影の名前（012000_000）なので、後の撮影が最古と出る
        assertEquals(second.time, stats.firstDate?.time)
        assertTrue(stats.firstDate!!.after(first))
    }
}
