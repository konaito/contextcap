package app.imichat.contextcap

import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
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
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

/// 保存形式 `<root>/YYYY-MM-DD/HHmmss_SSS.jpg` の不変条件（docs/invariants.md の F 節）。
/// 過去の不具合（属性ではなくパスから読む、.gN 接尾辞）の再発防止は cc-bugprop の範囲なので、ここでは扱わない。
class InvariantCaptureFileTest {
    private val original = TimeZone.getDefault()

    @AfterTest
    fun restore() = TimeZone.setDefault(original)

    /// 2020-01-01〜2040-01-01 の ms
    private val instants = Arb.long(1_577_836_800_000L, 2_208_988_800_000L)

    private fun pathOf(d: Date) = File("/root/${CaptureFile.dayDirName(d)}/${CaptureFile.timeStem(d)}.jpg")

    @Test
    fun `F1 夏時間の無い TZ では名前から撮影時刻へ戻せる`() = invariantProperty {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Tokyo"))
        checkAll(PropTestConfig(iterations = 5_000), instants) { ms ->
            assertEquals(ms, CaptureFile.captureDateOf(pathOf(Date(ms)))?.time)
        }
    }

    @Test
    fun `F2 夏時間の無い TZ では名前の辞書順が撮影時刻の順`() = invariantProperty {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Tokyo"))
        checkAll(PropTestConfig(iterations = 5_000), instants, instants) { a, b ->
            val ka = "${CaptureFile.dayDirName(Date(a))} ${CaptureFile.timeStem(Date(a))}"
            val kb = "${CaptureFile.dayDirName(Date(b))} ${CaptureFile.timeStem(Date(b))}"
            assertEquals(a.compareTo(b).coerceIn(-1, 1), ka.compareTo(kb).coerceIn(-1, 1))
        }
    }

    /// 反例: 夏時間が終わる 1 時間は同じ名前が 2 回出る。後の撮影が前の撮影と同じパスになり、
    /// 名前から戻すとどちらか一方の時刻になる。辞書順も時刻順と逆になる
    @Test
    fun `F1 F2 の反例 夏時間の終わり（America New_York 2026-11-01）`() {
        TimeZone.setDefault(TimeZone.getTimeZone("America/New_York"))
        val earlier = Date(1_793_509_200_000L + 30 * 60_000L) // 2026-11-01 01:30 EDT = 05:30Z
        val later = Date(earlier.time + 60 * 60_000L)          // 2026-11-01 01:30 EST = 06:30Z
        assertEquals(pathOf(earlier), pathOf(later))
        // 名前から戻すと EST 側（後の撮影）の時刻になる。先の撮影の時刻は名前から復元できない
        assertEquals(later.time, CaptureFile.captureDateOf(pathOf(earlier))?.time)
        val beforeTurn = Date(later.time - 5 * 60_000L)          // 01:25 EST（06:25Z、earlier より後）
        val k1 = CaptureFile.timeStem(earlier)                 // 013000_000
        val k2 = CaptureFile.timeStem(beforeTurn)              // 012500_000
        assertTrue(earlier.before(beforeTurn) && k1 > k2)
    }

    /// F1（#35 の上書き）: 同じ基底名の画像（`.gN` を含む）が既にあれば、保存先はそれと別の空いている名前。
    /// 名前は規約どおりで、戻すと撮影時刻から 1 秒以内の時刻になる
    @Test
    fun `F1 同じ名前の画像があれば保存先は別の空いている名前`() {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Tokyo"))
        val d = Date(1_767_582_000_000L) // 2026-01-05 12:00:00.000 JST
        for (variant in listOf(".jpg", ".g1.jpg", ".g2.jpg", ".g3.jpg")) {
            val root = Files.createTempDirectory("inv-names").toFile()
            try {
                val dir = File(root, CaptureFile.dayDirName(d)).apply { mkdirs() }
                File(dir, CaptureFile.timeStem(d) + variant).writeBytes(ByteArray(1))
                val target = assertNotNull(CaptureFile.saveFile(root, d), variant)
                assertFalse(target.exists(), "$variant → ${target.name}")
                assertTrue(CaptureFile.baseNameOf(target) != CaptureFile.timeStem(d), "$variant → ${target.name}")
                val back = assertNotNull(CaptureFile.captureDateOf(target), target.name)
                assertTrue(back.time - d.time in 1..999, "$variant → ${target.name}")
            } finally {
                root.deleteRecursively()
            }
        }
    }

    /// F1（#35 の上書き）: 夏時間の終わりの 1 時間に撮っても、先の撮影の画像を上書きしない。
    /// 撮影の経路と同じく `saveFile` の返す先に書き、書いた枚数と残った枚数が同じになる。
    /// 1 時間ずらした組（同じ名前になる）と、1 ms ずつ並ぶ撮影（進めた先も埋まっている）を混ぜる
    @Test
    fun `F1 夏時間の終わりでも撮った枚数だけ画像が残る`() = invariantProperty {
        TimeZone.setDefault(TimeZone.getTimeZone("America/New_York"))
        val edt0100 = 1_793_509_200_000L // 2026-11-01 01:00 EDT = 05:00Z
        checkAll(
            PropTestConfig(iterations = 300),
            Arb.list(Arb.long(0L, 3_599_999L), 1..20),
            Arb.int(0, 3),
        ) { offsets, burst ->
            val root = Files.createTempDirectory("inv-names").toFile()
            try {
                // EDT の撮影、同じ名前になる EST の撮影、その直後に 1 ms ずつの撮影を burst 枚
                val times = offsets.distinct().flatMap { o ->
                    val est = edt0100 + o + 3_600_000L
                    listOf(edt0100 + o, est) + (1..burst).map { est + it }
                }.distinct().sorted()
                for (t in times) {
                    val target = assertNotNull(CaptureFile.saveFile(root, Date(t)))
                    assertFalse(target.exists(), target.path)
                    target.parentFile!!.mkdirs()
                    target.writeBytes(ByteArray(1))
                }
                val saved = root.walkTopDown().filter { it.isFile }.toList()
                assertEquals(times.size, saved.size)
                for (f in saved) assertNotNull(CaptureFile.captureDateOf(f), f.path)
            } finally {
                root.deleteRecursively()
            }
        }
    }

    /// F3（#36 で直した）: 規約外の名前は null。macOS 側 `InvariantCaptureFileTests` と同じ表。
    /// 直す前は 2026-1-5 の日付と、末尾に余分な文字がある名前（`SimpleDateFormat.parse` は読めた所で止まる）を受け付けた
    @Test
    fun `F3 規約外の名前は null`() {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Tokyo"))
        for (path in NON_CANONICAL) {
            assertNull(CaptureFile.captureDateOf(File("/root/$path")), path)
        }
        for (path in CANONICAL) {
            val d = assertNotNull(CaptureFile.captureDateOf(File("/root/$path")), path)
            val (day, name) = path.split('/')
            assertEquals(day, CaptureFile.dayDirName(d), path)
            assertEquals(CaptureFile.baseNameOf(File(name)), CaptureFile.timeStem(d), path)
        }
    }

    /// F3 の正の側: 受け付けた名前は、時刻に戻してまた名前にすると同じ値の時刻を指す。
    /// 規約どおりの名前（2 桁・3 桁の数字の組）だけを生成すると必ず往復する
    @Test
    fun `F3 規約どおりの名前は往復する`() = invariantProperty {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Tokyo"))
        checkAll(
            PropTestConfig(iterations = 5_000),
            Arb.int(2020, 2039), Arb.int(1, 12), Arb.int(1, 28),
            Arb.int(0, 23), Arb.int(0, 59), Arb.int(0, 59), Arb.int(0, 999),
        ) { y, mo, d, h, mi, s, ms ->
            val day = "%04d-%02d-%02d".format(y, mo, d)
            val stem = "%02d%02d%02d_%03d".format(h, mi, s, ms)
            val back = CaptureFile.captureDateOf(File("/root/$day/$stem.jpg"))
            assertNotNull(back)
            assertEquals(day, CaptureFile.dayDirName(back))
            assertEquals(stem, CaptureFile.timeStem(back))
        }
    }

    companion object {
        /// 規約外の名前（root からの相対パス）。macOS 側 `InvariantCaptureFileTests.nonCanonical` と同じ並び
        val NON_CANONICAL = listOf(
            "2026-1-5/120000_000.jpg",          // 桁の足りない日付
            "2026-01-05/120000_000x.jpg",       // 末尾に余分な文字
            "2026-01-05/120000_000.g4.jpg",     // 規約に無い世代
            "2026-01-05/120000_000.G1.jpg",     // 大文字の世代
            "2026-01-05/120000_000.jpg.tmp",    // 書き込み途中の一時ファイル
            "2026-01-05/12000_0000.jpg",        // 区切りの位置が違う
            "2026-01-05/120000_00.jpg",         // ミリ秒が 2 桁
            "2026-01-05/1200000_000.jpg",       // 時刻が 7 桁
            "2026-01-05/120000-000.jpg",        // 区切りの文字が違う
            "２０２６-01-05/120000_000.jpg",     // 全角の数字
            "2026-01-05/１20000_000.jpg",       // 全角の数字
            " 2026-01-05/120000_000.jpg",       // 先頭に空白
            "2026-01-05/ 120000_000.jpg",       // 基底名の先頭に空白
            "2026-13-05/120000_000.jpg",        // 13 月
            "2026-02-30/120000_000.jpg",        // 2 月 30 日
            "2026-01-05/240000_000.jpg",        // 24 時
            "2026-01-05/126000_000.jpg",        // 60 分
            "2026-01-05/120060_000.jpg",        // 60 秒
            "notadate/whatever.jpg",
        )

        /// 規約どおりの名前。`.gN` は既存アーカイブに残る正規の変種
        val CANONICAL = listOf(
            "2026-01-05/120000_000.jpg",
            "2026-01-05/120000_000.g1.jpg",
            "2026-01-05/120000_000.g2.jpg",
            "2026-01-05/120000_000.g3.jpg",
            "2024-02-29/000000_000.jpg",
            "2026-12-31/235959_999.jpg",
        )
    }
}
