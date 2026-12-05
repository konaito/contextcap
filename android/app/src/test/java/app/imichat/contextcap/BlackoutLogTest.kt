package app.imichat.contextcap

import java.io.File
import java.nio.file.Files
import java.util.Calendar
import java.util.Date
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse

class BlackoutLogTest {

    private val root: File = Files.createTempDirectory("contextcap-blackout").toFile()

    @AfterTest
    fun cleanup() {
        root.deleteRecursively()
    }

    private fun date(day: Int, hour: Int, minute: Int): Date {
        val cal = Calendar.getInstance()
        cal.clear()
        cal.set(2026, Calendar.AUGUST, day, hour, minute, 0)
        return cal.time
    }

    private fun dayDir(date: Date): File =
        File(root, CaptureFile.dayDirName(date)).apply { mkdirs() }

    private fun record(log: BlackoutLog, date: Date, uninformative: Boolean) {
        log.record(dayDir(date), date, CaptureFile.timeStem(date), uninformative)
    }

    private fun lines(date: Date): List<String> {
        val file = File(dayDir(date), BlackoutLog.FILE_NAME)
        return if (file.isFile) file.readLines().filter { it.isNotBlank() } else emptyList()
    }

    @Test
    fun `情報のある画面が続く間はファイルを作らない`() {
        val log = BlackoutLog()
        val d = date(16, 10, 0)
        record(log, d, uninformative = false)
        record(log, date(16, 10, 1), uninformative = false)
        assertFalse(File(dayDir(d), BlackoutLog.FILE_NAME).exists())
    }

    @Test
    fun `黒に入った時刻を start として残す`() {
        val log = BlackoutLog()
        record(log, date(16, 10, 0), uninformative = false)
        val start = date(16, 10, 1)
        record(log, start, uninformative = true)
        assertEquals(
            listOf("""{"t":"${CaptureFile.timeStem(start)}","state":"start"}"""),
            lines(start),
        )
    }

    @Test
    fun `黒が続いても行は増えない`() {
        val log = BlackoutLog()
        val start = date(16, 10, 0)
        record(log, start, uninformative = true)
        record(log, date(16, 10, 1), uninformative = true)
        record(log, date(16, 10, 2), uninformative = true)
        assertEquals(1, lines(start).size)
    }

    @Test
    fun `黒から抜けた時刻を end として残す`() {
        val log = BlackoutLog()
        record(log, date(16, 10, 0), uninformative = true)
        val end = date(16, 11, 0)
        record(log, end, uninformative = false)
        assertEquals(
            """{"t":"${CaptureFile.timeStem(end)}","state":"end"}""",
            lines(end).last(),
        )
    }

    @Test
    fun `最初の記録が黒でも start を残す`() {
        val log = BlackoutLog()
        val start = date(16, 10, 0)
        record(log, start, uninformative = true)
        assertEquals(1, lines(start).size)
    }

    @Test
    fun `日付をまたいで黒が続いたら翌日のファイルにも start を残す`() {
        // 日ごとのファイルだけ見れば区間が復元できるようにする
        val log = BlackoutLog()
        val first = date(16, 23, 59)
        record(log, first, uninformative = true)
        val next = date(17, 0, 0)
        record(log, next, uninformative = true)
        assertEquals(1, lines(first).size)
        assertEquals(
            listOf("""{"t":"${CaptureFile.timeStem(next)}","state":"start"}"""),
            lines(next),
        )
    }

    // サービスが作り直されると BlackoutLog も作り直され、メモリの状態が消える（#38）。
    // 回収分の blackouts.jsonl で start が 2 行続く 20 か所のうち 19 か所は、間に保存された
    // （情報のある）画像があった。1 つのインスタンスなら、その最初の 1 枚で end を書いている

    @Test
    fun `作り直された後の情報ある画面で 前のインスタンスの区間の end を書く`() {
        val start = date(16, 10, 0)
        record(BlackoutLog(), start, uninformative = true)
        val log = BlackoutLog()
        val end = date(16, 10, 5)
        record(log, end, uninformative = false)
        val again = date(16, 10, 10)
        record(log, again, uninformative = true)
        assertEquals(
            listOf(
                """{"t":"${CaptureFile.timeStem(start)}","state":"start"}""",
                """{"t":"${CaptureFile.timeStem(end)}","state":"end"}""",
                """{"t":"${CaptureFile.timeStem(again)}","state":"start"}""",
            ),
            lines(start),
        )
    }

    @Test
    fun `作り直しの前後とも黒なら start を書き直さない`() {
        val start = date(16, 10, 0)
        record(BlackoutLog(), start, uninformative = true)
        record(BlackoutLog(), date(16, 10, 5), uninformative = true)
        assertEquals(1, lines(start).size)
    }

    @Test
    fun `黒のまま日をまたいで作り直されても 翌日の最初の情報ある画面で end を書く`() {
        // 作り直さずに続いた場合と同じ行を書く（翌日のファイルは end で始まる）
        record(BlackoutLog(), date(16, 23, 59), uninformative = true)
        val end = date(17, 0, 10)
        record(BlackoutLog(), end, uninformative = false)
        assertEquals(listOf("""{"t":"${CaptureFile.timeStem(end)}","state":"end"}"""), lines(end))
    }

    @Test
    fun `前のインスタンスが end まで書いていれば 作り直し後の情報ある画面では何も書かない`() {
        val start = date(16, 10, 0)
        val first = BlackoutLog()
        record(first, start, uninformative = true)
        record(first, date(16, 10, 1), uninformative = false)
        record(BlackoutLog(), date(16, 10, 5), uninformative = false)
        assertEquals(2, lines(start).size)
    }

    @Test
    fun `読めない行や途中で切れた行があっても 最後に読めた状態を使う`() {
        val start = date(16, 10, 0)
        val file = File(dayDir(start), BlackoutLog.FILE_NAME)
        file.writeText(
            "\u0000\u0000" + """{"t":"${CaptureFile.timeStem(start)}","state":"start"}""" + "\n" +
                "not json\n" + """{"t":"100100_000","sta""",
        )
        record(BlackoutLog(), date(16, 10, 2), uninformative = true)
        // 黒が続いているので start は書かない（何も書き足さない）
        assertEquals(1, Regex(""""state":"start"""").findAll(file.readText()).count())
        assertEquals(false, file.readText().endsWith("\n"))
    }
}
