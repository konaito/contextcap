package app.imichat.contextcap.property

import io.kotest.property.Arb
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.list
import io.kotest.property.arbitrary.map
import java.io.File
import java.nio.file.Files
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId
import java.time.format.DateTimeFormatter

/// property test が共有する合成データの道具。端末の実データは使わない。
///
/// 撮影時刻の正解は java.time で作り、名前もここで組み立てる。製品の `CaptureFile` を
/// 正解側で使うと、試験の対象と正解が同じ実装になって何も確かめられないため。
internal object Fixtures {
    private val DAY = DateTimeFormatter.ofPattern("yyyy-MM-dd")
    private val STEM = DateTimeFormatter.ofPattern("HHmmss_SSS")

    /// 撮影時刻（ローカル時刻）。5〜8 月だけを使う。夏時間の切り替わりで
    /// 存在しない・二重にある時刻を作らないため（北半球も南半球もこの間は切り替わらない）
    data class Shot(val at: LocalDateTime) {
        val day: String get() = at.format(DAY)
        val stem: String get() = at.format(STEM)
        val epochMillis: Long get() = at.atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()
        fun name(gen: Int = 0): String = if (gen == 0) "$stem.jpg" else "$stem.g$gen.jpg"
    }

    /// 2020〜2030 年の 5〜8 月のどこか（ミリ秒まで）
    val shot: Arb<Shot> = Arb.int(0, Int.MAX_VALUE).map { seed ->
        val r = java.util.Random(seed.toLong())
        val date = LocalDate.of(2020 + r.nextInt(11), 5 + r.nextInt(4), 1 + r.nextInt(30))
        Shot(date.atStartOfDay().plusNanos(r.nextLong(0, 86_400_000L) * 1_000_000L))
    }

    /// 基準時刻（6 月に寄せる）から最大約 4 日ずらした、互いに異なる時刻の列（古い順ではない）。
    /// 同じ時刻が 2 枚あると「古い順」が listFiles の順で決まってしまうので、重ねない
    fun distinctShots(base: LocalDateTime, offsets: List<Int>): List<Shot> =
        offsets.distinct().map { Shot(base.withMonth(6).plusSeconds(it * 7L).plusNanos((it % 1000) * 1_000_000L)) }

    fun distinctOffsets(min: Int, max: Int) = Arb.list(Arb.int(0, 50_000), min..max)

    /// 毎回まっさらな一時ディレクトリで動かし、終わったら消す
    inline fun <T> withTempRoot(block: (File) -> T): T {
        val root = Files.createTempDirectory("contextcap-prop").toFile()
        try {
            return block(root)
        } finally {
            root.deleteRecursively()
        }
    }

    fun writeJpg(root: File, shot: Shot, size: Int, gen: Int = 0): File {
        val dir = File(root, shot.day).apply { mkdirs() }
        return File(dir, shot.name(gen)).apply { writeBytes(ByteArray(size)) }
    }

    /// `OcrLog.append` と同じ形の完全な 1 行（改行なし）。テキストは引用符とバックスラッシュだけ逃がす
    fun ocrRow(stem: String, status: String, text: String = "", gen: Int = 0): String {
        val escaped = text.replace("\\", "\\\\").replace("\"", "\\\"").replace("\n", "\\n")
        val err = if (status == "failed") ""","err":"decode failed"""" else ""
        return """{"t":"$stem","gen":$gen,"w":1080,"h":2400,"bytes":95000,"lines":3,"ms":320,""" +
            """"status":"$status","text":"$escaped"$err}"""
    }

    fun appendRaw(root: File, day: String, text: String) {
        File(File(root, day).apply { mkdirs() }, "ocr.jsonl").appendText(text)
    }

    /// 1 枚を「文字が確定した」状態にする（ok の完全な行を書く）
    fun markSecured(root: File, shot: Shot) = appendRaw(root, shot.day, ocrRow(shot.stem, "ok", "hello") + "\n")

    fun epochOf(at: LocalDateTime): Long = at.atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()

    fun localOf(epochMillis: Long): LocalDateTime =
        LocalDateTime.ofInstant(Instant.ofEpochMilli(epochMillis), ZoneId.systemDefault())
}
