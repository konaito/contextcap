package app.imichat.contextcap

import java.io.File
import java.nio.file.Files
import java.util.Calendar
import java.util.Date
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

class TouchLogTest {

    private val root: File = Files.createTempDirectory("contextcap-touch").toFile()

    @AfterTest
    fun cleanup() {
        root.deleteRecursively()
    }

    private fun date(day: Int, hour: Int, minute: Int, second: Int = 0): Date {
        val cal = Calendar.getInstance()
        cal.clear()
        cal.set(2026, Calendar.DECEMBER, day, hour, minute, second)
        return cal.time
    }

    private fun lines(date: Date): List<String> {
        val file = File(File(root, CaptureFile.dayDirName(date)), TouchLog.FILE_NAME)
        return if (file.isFile) file.readLines().filter { it.isNotBlank() } else emptyList()
    }

    @Test
    fun `数え始めに on を書き、最初の tick は触れていなくても書く`() {
        val log = TouchLog(root)
        log.start(date(3, 10, 0, 0))
        log.tick(date(3, 10, 0, 10))
        assertEquals(
            listOf("""{"t":"100000_000","state":"on"}""", """{"t":"100010_000","n":0}"""),
            lines(date(3, 10, 0)),
        )
    }

    @Test
    fun `触れた回数を tick ごとにまとめ、触れない tick は書かない`() {
        val log = TouchLog(root)
        log.start(date(3, 10, 0, 0))
        log.tick(date(3, 10, 0, 10))
        repeat(3) { log.touched() }
        log.tick(date(3, 10, 0, 20))
        log.tick(date(3, 10, 0, 30))
        log.touched()
        log.tick(date(3, 10, 0, 40))
        assertEquals(
            listOf(
                """{"t":"100000_000","state":"on"}""",
                """{"t":"100010_000","n":0}""",
                """{"t":"100020_000","n":3}""",
                """{"t":"100040_000","n":1}""",
            ),
            lines(date(3, 10, 0)),
        )
    }

    @Test
    fun `触れない間は 60 秒に 1 回だけ n 0 を書く`() {
        val log = TouchLog(root)
        log.start(date(3, 10, 0, 0))
        // 10 分間、10 秒ごとの tick で一度も触れない
        for (s in 10..600 step 10) log.tick(date(3, 10, s / 60, s % 60))
        val zeros = lines(date(3, 10, 0)).count { it.endsWith("\"n\":0}") }
        // 10 秒の最初の 1 行 + 60 秒ごと（70, 130, ..., 550 秒）の 9 行
        assertEquals(10, zeros)
    }

    @Test
    fun `数えていない間の接触は捨て、off に理由を書く`() {
        val log = TouchLog(root)
        log.touched()
        log.start(date(3, 10, 0, 0))
        log.touched()
        log.stop(date(3, 10, 0, 5), TouchLog.REASON_EXCLUDED)
        log.touched()
        log.tick(date(3, 10, 0, 10))
        log.start(date(3, 10, 0, 20))
        log.tick(date(3, 10, 0, 30))
        assertEquals(
            listOf(
                """{"t":"100000_000","state":"on"}""",
                """{"t":"100005_000","state":"off","reason":"excluded"}""",
                """{"t":"100020_000","state":"on"}""",
                """{"t":"100030_000","n":0}""",
            ),
            lines(date(3, 10, 0)),
        )
    }

    @Test
    fun `同じ状態を重ねて書かない`() {
        val log = TouchLog(root)
        log.stop(date(3, 10, 0, 0), TouchLog.REASON_SCREEN_OFF)
        log.start(date(3, 10, 0, 1))
        log.start(date(3, 10, 0, 2))
        log.stop(date(3, 10, 0, 3), TouchLog.REASON_SCREEN_OFF)
        log.stop(date(3, 10, 0, 4), TouchLog.REASON_PAUSED)
        assertEquals(
            listOf(
                """{"t":"100001_000","state":"on"}""",
                """{"t":"100003_000","state":"off","reason":"screen_off"}""",
            ),
            lines(date(3, 10, 0)),
        )
    }

    @Test
    fun `日付が変わったら新しい日のファイルに on を書き直す`() {
        val log = TouchLog(root)
        log.start(date(3, 23, 59, 50))
        log.tick(date(3, 23, 59, 55))
        log.touched()
        log.tick(date(4, 0, 0, 5))
        assertEquals(
            listOf("""{"t":"000005_000","state":"on"}""", """{"t":"000005_000","n":1}"""),
            lines(date(4, 0, 0)),
        )
    }

    @Test
    fun `書き込みに失敗しても例外を外に出さない`() {
        val log = TouchLog(root) { _, _ -> throw java.io.IOException("disk full") }
        log.start(date(3, 10, 0, 0))
        log.touched()
        log.tick(date(3, 10, 0, 10))
        assertTrue(log.isObserving)
    }
}
