package app.imichat.contextcap

import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.long
import io.kotest.property.checkAll

import java.io.File
import java.util.Date
import java.util.TimeZone
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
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

    /// 反例: 規約外の名前を null にしない。文書（「規約外の名前なら null」）と食い違う。
    /// 桁の足りない日付と時刻を受け付け、規約どおりの名前に戻すと別の文字列になる
    @Test
    fun `F3 の反例 規約外の名前を受け付ける`() {
        TimeZone.setDefault(TimeZone.getTimeZone("Asia/Tokyo"))
        val odd = File("/root/2026-1-5/120000_000.jpg")
        val d = CaptureFile.captureDateOf(odd)
        assertNotNull(d)
        assertEquals("2026-01-05", CaptureFile.dayDirName(d))
        // 末尾に余分な文字がある名前も受け付ける（SimpleDateFormat.parse は先頭から読めた所で止まる）
        val trailing = CaptureFile.captureDateOf(File("/root/2026-01-05/120000_000x.jpg"))
        assertEquals(CaptureFile.captureDateOf(File("/root/2026-01-05/120000_000.jpg")), trailing)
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
}
