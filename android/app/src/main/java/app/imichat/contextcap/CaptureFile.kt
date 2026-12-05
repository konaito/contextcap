package app.imichat.contextcap

import java.io.File
import java.text.ParseException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/// 保存ファイルの命名規約: <root>/YYYY-MM-DD/HHmmss_SSS[.gN].jpg
/// 撮影時刻はファイル属性ではなくパスから解釈する（再圧縮でファイルが作り直されても不変）。
object CaptureFile {
    const val DAY_FORMAT = "yyyy-MM-dd"
    const val TIME_FORMAT = "HHmmss_SSS"

    // SimpleDateFormat はスレッドセーフでないため都度生成する。
    // lenient を切らないと "notadate" のような文字列を誤って解釈する
    private fun parser() = SimpleDateFormat("$DAY_FORMAT $TIME_FORMAT", Locale.US).apply {
        isLenient = false
    }

    fun dayDirName(date: Date): String = SimpleDateFormat(DAY_FORMAT, Locale.US).format(date)

    fun timeStem(date: Date): String = SimpleDateFormat(TIME_FORMAT, Locale.US).format(date)

    /// 撮影時刻 date の画像を書く先（`<root>/YYYY-MM-DD/HHmmss_SSS.jpg`）。macOS 側 `CaptureFile.saveURL` と対。
    /// 同じ基底名の画像（`.gN` を含む）が既にあれば、空いている名前まで 1 ms ずつ進める。
    /// 名前は現地時刻なので、夏時間の終わりの 1 時間は同じ名前が 2 回出て、後の撮影が先の画像を上書きしていた（#35）。
    /// ocr.jsonl の同一性は基底名なので、世代違いでも同じ基底名は使わない。撮影は直列なので、確かめてから書けば足りる。
    /// [SAVE_SEARCH_LIMIT] 回進めても空かなければ null
    fun saveFile(root: File, date: Date): File? {
        for (step in 0 until SAVE_SEARCH_LIMIT) {
            val d = Date(date.time + step)
            val dir = File(root, dayDirName(d))
            val base = timeStem(d)
            val taken = (listOf("") + LEGACY_GENERATION_SUFFIXES.map { ".${it.second}" })
                .any { File(dir, "$base$it.jpg").exists() }
            if (!taken) return File(dir, "$base.jpg")
        }
        return null
    }

    /// 1 ms ずつ進める回数の上限（1 秒ぶん）。撮影は 5 秒おきなので、ふつうは 1 回目で空いている
    const val SAVE_SEARCH_LIMIT = 1000

    /// 過去に段階圧縮していた頃の接尾辞。**新規ファイルには付かない。**
    /// 2026-08-18 に再圧縮を廃止したが、既に .gN が付いたファイルが残っている環境では
    /// これを読めないと撮影時刻の解釈と OCR の同一性判定が壊れる。消さないこと。
    val LEGACY_GENERATION_SUFFIXES = listOf(1 to "g1", 2 to "g2", 3 to "g3")

    /// "162303_273.jpg" → 0, "162303_273.g2.jpg" → 2
    fun generationOf(file: File): Int {
        val stem = file.name.substringBeforeLast('.')
        for ((gen, suffix) in LEGACY_GENERATION_SUFFIXES) {
            if (stem.endsWith(".$suffix")) return gen
        }
        return 0
    }

    /// gen 接尾辞を除いた基底名（"162303_273.g1" → "162303_273"）
    fun baseNameOf(file: File): String {
        val stem = file.name.substringBeforeLast('.')
        for ((_, suffix) in LEGACY_GENERATION_SUFFIXES) {
            if (stem.endsWith(".$suffix")) return stem.dropLast(suffix.length + 1)
        }
        return stem
    }

    /// 親ディレクトリ名 + 基底名から撮影時刻を解釈する。規約外の名前なら null
    fun captureDateOf(file: File): Date? {
        val day = file.parentFile?.name ?: return null
        return try {
            parser().parse("$day ${baseNameOf(file)}")
                // parse は先頭から読めた所で止まり、桁の足りない数字（2026-1-5）も読むので、形も照合する（#36）
                ?.takeIf { isCanonical(day, baseNameOf(file)) }
        } catch (e: ParseException) {
            null
        }
    }

    private val DAY_SHAPE = Regex("[0-9]{4}-[0-9]{2}-[0-9]{2}")
    private val STEM_SHAPE = Regex("[0-9]{6}_[0-9]{3}")

    /// 日付ディレクトリ名が `YYYY-MM-DD`、基底名が `HHmmss_SSS` の形か。数字は ASCII の 0〜9 だけ。
    /// 値の範囲（13 月、24 時など）はパーサが落とす（macOS 側 `CaptureFile.isCanonical` と対）
    fun isCanonical(day: String, base: String): Boolean =
        DAY_SHAPE.matches(day) && STEM_SHAPE.matches(base)
}
