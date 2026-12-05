// 7e1f719: enqueue（撮影直後）と reconcile（起動時の拾い直し）が同じ画像を二重に積み、
// pendingCount が実際の枚数より多くなり、同じ画像を 2 回 OCR していた。
// 1f84bc4: a11y が外されて OcrIndexer が shutdown された後に execute して
// RejectedExecutionException で落ち、落ちたサービスはシステムに付け直されず撮影が止まった。
//
// OcrIndexer は android.util.Log を呼ぶ（JVM unit test では "not mocked" で投げる）。
// 充電していない間の enqueue は Log を通らないので、その経路で確かめる。
// setCharging は charging を立ててから Log.i で投げるので、そこだけ runCatching で包む。
// CaptureService 側の destroyed の競合は、Robolectric が無く Service を動かせないので試験にしない。
package app.imichat.contextcap.property

import app.imichat.contextcap.OcrIndexer
import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.bind
import io.kotest.property.arbitrary.boolean
import io.kotest.property.arbitrary.choice
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.list
import io.kotest.property.arbitrary.map
import io.kotest.property.checkAll
import kotlinx.coroutines.runBlocking
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals

class OcrIndexerQueueProperty {

    @Test
    fun `充電していない間は、重複を含む列を積んでも pendingCount は異なるファイルの数`() = runBlocking<Unit> {
        // ファイルは 1〜20 種類、積む回数は 0〜80 回。毎回 File を作り直す（同じパスの別インスタンス）
        checkAll(PropTestConfig(iterations = 500), Arb.int(1, 20), Arb.list(Arb.int(0, 19), 0..80)) { kinds, picks ->
            Fixtures.withTempRoot { root ->
                val indexer = OcrIndexer(root)
                try {
                    val paths = picks.map { File(root, "2026-06-01/12${"%04d".format(it % kinds)}_000.jpg") }
                    paths.forEachIndexed { i, f ->
                        indexer.enqueue(File(f.path))
                        assertEquals(paths.take(i + 1).map { it.absolutePath }.toSet().size, indexer.pendingCount, "${i + 1} 回目の後")
                    }
                } finally {
                    indexer.shutdown()
                }
            }
        }
    }

    private sealed interface Op {
        data class Enqueue(val index: Int) : Op
        data class SetCharging(val value: Boolean) : Op
    }

    private val op: Arb<Op> = Arb.choice(
        Arb.int(0, 9).map { Op.Enqueue(it) },
        Arb.boolean().map { Op.SetCharging(it) },
    )

    @Test
    fun `shutdown の後に enqueue と setCharging をどう流しても例外が外に出ない`() = runBlocking<Unit> {
        checkAll(
            PropTestConfig(iterations = 500),
            Arb.bind(Arb.list(op, 0..30), Arb.int(0, 9), Arb.list(op, 0..30)) { before, i, after -> Triple(before, i, after) },
        ) { (before, forced, after) ->
            // 「充電中にしてから積む」を必ず 1 回は含める。落ちたのはこの形
            val ops = before + Op.SetCharging(true) + Op.Enqueue(forced) + after
            Fixtures.withTempRoot { root ->
                val indexer = OcrIndexer(root)
                indexer.shutdown()
                val enqueued = HashSet<String>()
                for (o in ops) {
                    when (o) {
                        is Op.SetCharging -> runCatching { indexer.setCharging(o.value) }
                        is Op.Enqueue -> {
                            val f = File(root, "2026-06-01/12${"%04d".format(o.index)}_000.jpg")
                            // ここは包まない。投げたらそのまま試験が落ちる
                            indexer.enqueue(f)
                            enqueued += f.absolutePath
                        }
                    }
                    // 消化は始まらないので、積んだ分がそのまま残る（draining が立ったままにならない）
                    assertEquals(enqueued.size, indexer.pendingCount, "$o の後")
                }
            }
        }
    }
}
