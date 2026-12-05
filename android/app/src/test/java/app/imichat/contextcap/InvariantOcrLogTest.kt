package app.imichat.contextcap

import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.Codepoint
import io.kotest.property.arbitrary.ascii
import io.kotest.property.arbitrary.bind
import io.kotest.property.arbitrary.boolean
import io.kotest.property.arbitrary.choice
import io.kotest.property.arbitrary.element
import io.kotest.property.arbitrary.hiragana
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.katakana
import io.kotest.property.arbitrary.list
import io.kotest.property.arbitrary.long
import io.kotest.property.arbitrary.orNull
import io.kotest.property.arbitrary.string
import io.kotest.property.arbitrary.whitespace
import io.kotest.property.checkAll
import java.io.File
import java.nio.file.Files
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/// ocr.jsonl（OcrLog）の不変条件（docs/invariants.md の O 節）。
/// failed と壊れた行を削除の判断に使わない件の再発防止は cc-bugprop の範囲。
class InvariantOcrLogTest {
    private val dir: File = Files.createTempDirectory("inv-ocrlog").toFile()

    @AfterTest
    fun cleanup() {
        dir.deleteRecursively()
    }

    /// 制御文字・引用符・バックスラッシュ・改行・かな・空白を混ぜた文字列
    private val text = Arb.string(
        0..60,
        Arb.choice(Codepoint.ascii(), Codepoint.hiragana(), Codepoint.katakana(), Codepoint.whitespace()),
    )

    private val stems = Arb.bind(Arb.int(0, 23), Arb.int(0, 59), Arb.int(0, 59), Arb.int(0, 999)) { h, m, s, ms ->
        "%02d%02d%02d_%03d".format(h, m, s, ms)
    }

    private val entries = Arb.bind(
        stems, Arb.int(0, 3), Arb.int(0, 4000), Arb.long(0, 10_000_000), Arb.element("ok", "empty", "failed"),
        text, text.orNull(0.5),
    ) { stem, gen, w, bytes, status, t, err ->
        OcrLog.Entry(stem, gen, w, w, bytes, t.count { it == '\n' } + 1, bytes % 1000, status, t, err)
    }

    @Test
    fun `O1 append した行は parseLine で同じ値に戻る（ファイルを通しても）`() = invariantProperty {
        checkAll(PropTestConfig(iterations = 3_000), entries) { e ->
            val f = File(dir, OcrLog.FILE_NAME)
            f.delete()
            OcrLog.append(dir, e)
            val lines = f.readLines()
            assertEquals(1, lines.size) // 本文の改行はエスケープされ、1 件 1 行
            assertEquals(e, OcrLog.parseLine(lines[0]))
        }
    }

    /// 反例（契約の外）: 対になっていないサロゲートは UTF-8 で書けず `?` になる。
    /// ML Kit が返すのは正しい Unicode なので、撮影の経路では起きない
    @Test
    fun `O1 の反例 対のないサロゲートは往復しない`() {
        val e = OcrLog.Entry("120000_000", 0, 1, 1, 1, 1, 1, "ok", "\uD800")
        OcrLog.append(dir, e)
        assertEquals("?", OcrLog.readDay(dir).single().text)
    }

    /// O2: 書いた行がどこで途切れても（途切れた後に次の行が同じ行へ続けて書かれても）、
    /// textSecuredStems ⊆ indexedStems。つまり削除してよいと判断した画像は、必ず「読んだ」扱いで、
    /// 読み直しの対象からも外れている
    @Test
    fun `O2 途中で切れた書き込みがあっても textSecuredStems は indexedStems に含まれる`() = invariantProperty {
        checkAll(
            PropTestConfig(iterations = 1_000),
            Arb.list(Arb.bind(entries, Arb.boolean(), Arb.int(0, 10_000)) { e, torn, cut -> Triple(e, torn, cut) }, 0..8),
        ) { writes ->
            val f = File(dir, OcrLog.FILE_NAME)
            f.delete()
            for ((e, torn, cut) in writes) {
                if (!torn) {
                    OcrLog.append(dir, e)
                } else {
                    // append と同じ行を、途中で落ちたものとして改行なしで書く
                    val probe = Files.createTempDirectory("inv-ocrlog-probe").toFile()
                    OcrLog.append(probe, e)
                    val full = File(probe, OcrLog.FILE_NAME).readText().removeSuffix("\n")
                    probe.deleteRecursively()
                    f.appendText(full.take(cut % (full.length + 1)))
                }
            }
            // 規約どおりの stem に限る。形式外の値が入る件は下の反例を参照
            val stem = Regex("""\d{6}_\d{3}""")
            assertTrue(OcrLog.textSecuredStems(dir).filter(stem::matches).all { it in OcrLog.indexedStems(dir) })
        }
    }

    /// O2 の形式外の stem（#40 で直った）: `{"t":` まで書いて落ちた行に次の行が続くと、以前は
    /// `{"t":"120010_000"` という形式外の文字列が textSecuredStems に入った。
    /// 文字列でない値は整数だけを受け付けるようにしたので、この行は読めない行として捨てる
    @Test
    fun `O2 t の値の前で切れた行に次の行が続いても 形式外の stem は入らない`() {
        File(dir, OcrLog.FILE_NAME).writeText("""{"t":""")
        OcrLog.append(dir, OcrLog.Entry("120010_000", 0, 1, 1, 1, 1, 1, "ok", "x"))
        assertEquals(emptySet(), OcrLog.textSecuredStems(dir))
        assertEquals(emptySet(), OcrLog.indexedStems(dir))
        assertEquals(emptyList(), OcrLog.readDay(dir))
    }

    /// O3（#40）: 数値の欄で途切れた行に次の行が続けて書かれても、2 行を 1 件として読まない。
    /// 以前は途切れた側（120000_000）に次の行の status と本文が付き、status を書く前に落ちたのに
    /// 「文字が確定した」扱いになって、Retention が画像を消せた。
    /// 呑み込まれた側（120010_000）は indexedStems にも入らないので、追いつきの OCR が読み直す
    @Test
    fun `O3 数値の欄で途切れた行に次の行が続いても 途切れた側は文字確定にならない`() {
        val f = File(dir, OcrLog.FILE_NAME)
        f.writeText("""{"t":"120000_000","gen":0,"w":1080,"h":2400,"bytes":95""")
        OcrLog.append(dir, OcrLog.Entry("120010_000", 0, 1080, 2400, 95000, 3, 300, "ok", "next"))
        assertTrue("120000_000" !in OcrLog.textSecuredStems(dir))
        assertEquals(emptyList(), OcrLog.readDay(dir))
        assertTrue("120010_000" !in OcrLog.indexedStems(dir))
    }

    /// O3（#40）: 書いた行がどこで途切れ、その後ろに次の行が改行なしで続いても、
    /// 文字が確定したとみなす stem と readDay が返す 1 件は、最後の `}` まで書けた行のものだけ。
    /// stem は書くたびに変える（同じ stem の行が別にあると、どちらの行で確定したか区別できないため）
    @Test
    fun `O3 途切れた行に次の行が続いても 確定扱いは最後まで書けた行だけ`() = invariantProperty {
        var tornIntoNumber = 0
        checkAll(
            PropTestConfig(iterations = 2_000),
            Arb.list(Arb.bind(entries, Arb.boolean(), Arb.int(0, 10_000)) { e, torn, cut -> Triple(e, torn, cut) }, 1..8),
        ) { raw ->
            val writes = raw.distinctBy { it.first.timeStem }
            val f = File(dir, OcrLog.FILE_NAME)
            f.delete()
            // 最後の `}` と改行まで書けて、前の行に呑み込まれていない行
            val readable = mutableListOf<OcrLog.Entry>()
            // 直前に途切れた行を書いたか。書いたなら、次の行は同じ行の続きになる
            var glued = false
            for ((e, torn, cut) in writes) {
                val probe = Files.createTempDirectory("inv-ocrlog-probe").toFile()
                OcrLog.append(probe, e)
                val full = File(probe, OcrLog.FILE_NAME).readText().removeSuffix("\n")
                probe.deleteRecursively()
                if (!torn) {
                    f.appendText(full + "\n")
                    if (!glued) readable += e
                    glued = false
                } else {
                    // 最後の `}` を必ず落とし、改行も書かない
                    val kept = full.take(cut % full.length)
                    if (kept.isEmpty()) continue
                    f.appendText(kept)
                    glued = true
                    if (Regex(""""(gen|w|h|bytes|lines|ms)":-?\d*$""").containsMatchIn(kept)) tornIntoNumber++
                }
            }
            val securedExpected = readable.filter { it.status == "ok" || it.status == "empty" }.map { it.timeStem }.toSet()
            assertEquals(securedExpected, OcrLog.textSecuredStems(dir))
            assertEquals(readable.sortedBy { it.timeStem }, OcrLog.readDay(dir))
        }
        // 数値の欄の途中で切れた例に届いていること（#40 の形）
        assertTrue(tornIntoNumber > 100, "数値の欄で切れた例: $tornIntoNumber")
    }
}
