// 3ccd622: RemoteServer が合鍵なしで全履歴を返し、同じ端末の INTERNET 権限を持つ他アプリからも
// tailnet のアドレス経由で読めた（2026-10-22 の実機で uid 2000 から 200 OK）。
package app.imichat.contextcap.property

import app.imichat.contextcap.RemoteServer
import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.bind
import io.kotest.property.arbitrary.element
import io.kotest.property.arbitrary.enum
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.list
import io.kotest.property.arbitrary.map
import io.kotest.property.checkAll
import kotlinx.coroutines.runBlocking
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.nio.file.Files
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals

class RemoteServerAuthProperty {

    private val loopback: InetAddress = InetAddress.getByName("127.0.0.1")

    /// 合鍵に使う文字。本物は 43 文字の URL 安全な文字列（`RemoteAccess.newToken`）
    private val urlSafe = ('A'..'Z') + ('a'..'z') + ('0'..'9') + listOf('-', '_')
    private val token: Arb<String> = Arb.list(Arb.element(urlSafe), 1..64).map { it.joinToString("") }

    /// 誤った合鍵の作り方
    private enum class Wrong { RANDOM, PREFIX, EXTENDED, ONE_CHAR, CASE, EMPTY, PRINTABLE }

    /// どこで渡すか。BOTH_WRONG はヘッダとクエリの両方（403 の試験では両方とも正しい合鍵）
    private enum class Where { HEADER, QUERY, BOTH_WRONG, LOWERCASE_SCHEME }

    /// 制御文字を含む任意の ASCII（0〜127）
    private val asciiString: Arb<String> = Arb.list(Arb.int(0, 127).map { it.toChar() }, 0..30).map { it.joinToString("") }

    private data class Attempt(val wrong: Wrong, val where: Where, val seed: Int, val printable: String)

    private val attempts = Arb.list(
        Arb.bind(Arb.enum<Wrong>(), Arb.enum<Where>(), Arb.int(0, Int.MAX_VALUE), asciiString, ::Attempt),
        10..25,
    )

    @Test
    fun `正しい合鍵と一致しない要求は 200 にならない。整った形なら 401`() = runBlocking<Unit> {
        checkAll(PropTestConfig(iterations = 12), token, attempts) { key, tries ->
            withServer(key, isLocalPeer = { false }) { port ->
                for (attempt in tries) {
                    val presented = wrongFrom(key, attempt)
                    assertNotEquals(key, presented)
                    val wellFormed = attempt.wrong != Wrong.PRINTABLE
                    val status = when (attempt.where) {
                        Where.HEADER -> request(port, "/", "Authorization: Bearer $presented")
                        Where.QUERY -> request(port, "/?token=$presented", null)
                        Where.BOTH_WRONG -> request(port, "/?x=1&token=$presented", "Authorization: Bearer $presented")
                        Where.LOWERCASE_SCHEME -> request(port, "/", "authorization: bearer $presented")
                    }
                    if (wellFormed) {
                        assertEquals(401, status, "合鍵 '$key' に '$presented'（${attempt.where}）で 401 にならない")
                    } else {
                        assertNotEquals(200, status, "合鍵 '$key' に '$presented'（${attempt.where}）で 200")
                    }
                }
                // 対照: 正しい合鍵なら読める（試験が何も通さない形になっていないことの確認）
                assertEquals(200, request(port, "/", "Authorization: Bearer $key"))
                assertEquals(200, request(port, "/?token=$key", null))
            }
        }
    }

    @Test
    fun `接続元が自端末（loopback）なら正しい合鍵でも 403`() = runBlocking<Unit> {
        checkAll(PropTestConfig(iterations = 8), token, Arb.enum<Where>()) { key, where ->
            // isLocalPeer は既定（RemoteServer.isOwnAddress）のまま。loopback は自分とみなされる
            withServer(key, isLocalPeer = null) { port ->
                val status = when (where) {
                    Where.HEADER -> request(port, "/", "Authorization: Bearer $key")
                    Where.QUERY -> request(port, "/?token=$key", null)
                    Where.LOWERCASE_SCHEME -> request(port, "/", "authorization: bearer $key")
                    Where.BOTH_WRONG -> request(port, "/?token=$key", "Authorization: Bearer $key")
                }
                assertEquals(403, status, "自端末からの接続（$where）")
            }
        }
    }

    /// 3ccd622 のもう 1 つの指摘: 要求行とヘッダを上限なしで読んでいた（BufferedReader.readLine は改行まで溜める）。
    /// 上限（1 行 8KB、64 行、合計 32KB）を超えた要求は、正しい合鍵が付いていても 200 にならない。
    /// 上限の内側なら 200。上限を超えた要求は 400 を返して閉じるが、送り切る前に閉じられると
    /// 接続が切れて状態行を読めないことがあるので、その場合も「200 にならなかった」として数える
    @Test
    fun `上限を超える要求行とヘッダは正しい合鍵でも 200 にならない`() = runBlocking<Unit> {
        val over = Arb.bind(Arb.enum<Over>(), Arb.int(1, 3 * RemoteServer.MAX_LINE_BYTES)) { kind, extra -> kind to extra }
        checkAll(PropTestConfig(iterations = 10), token, Arb.list(over, 3..6)) { key, cases ->
            withServer(key, isLocalPeer = { false }) { port ->
                for ((kind, extra) in cases) {
                    val auth = "Authorization: Bearer $key"
                    val (target, headers) = when (kind) {
                        // 要求行だけで 8KB を超える
                        Over.LINE -> "/?pad=" + "a".repeat(RemoteServer.MAX_LINE_BYTES + extra % 4096) to listOf(auth)
                        // 1 行は小さいが 64 行を超える（Host と Authorization を含めて数える）
                        Over.COUNT -> "/" to listOf(auth) + List(RemoteServer.MAX_HEADERS + extra % 40) { "X-Pad-$it: 1" }
                        // 1 行は 8KB 以内、行数は 64 以内だが、合計が 32KB を超える
                        Over.BYTES -> "/" to listOf(auth) + List(RemoteServer.MAX_HEADER_BYTES / 8000 + 1 + extra % 3) {
                            "X-Pad-$it: " + "b".repeat(8000)
                        }
                    }
                    val status = runCatching { requestWith(port, target, headers) }.getOrNull()
                    assertNotEquals(200, status, "$kind extra=$extra で 200")
                }
                // 対照: 上限の内側（要求行 8KB 未満、ヘッダ 60 行）なら読める
                val inside = listOf("Authorization: Bearer $key") + List(58) { "X-Pad-$it: 1" }
                assertEquals(200, requestWith(port, "/?pad=" + "a".repeat(RemoteServer.MAX_LINE_BYTES - 100), inside))
            }
        }
    }

    private enum class Over { LINE, COUNT, BYTES }

    /// ヘッダを何行でも付けて 1 要求を送り、状態行の番号を返す
    private fun requestWith(port: Int, target: String, headers: List<String>): Int {
        Socket("127.0.0.1", port).use { s ->
            s.soTimeout = 5_000
            val sb = StringBuilder("GET $target HTTP/1.1\r\nHost: x\r\n")
            headers.forEach { sb.append(it).append("\r\n") }
            sb.append("\r\n")
            runCatching { s.getOutputStream().write(sb.toString().toByteArray(Charsets.ISO_8859_1)) }
            val line = s.getInputStream().bufferedReader(Charsets.ISO_8859_1).readLine()
                ?: error("応答が無い: ${target.take(40)}")
            return line.split(' ')[1].toInt()
        }
    }

    /// 誤った合鍵を 1 つ作る。どの作り方でも、トリムした結果が正しい合鍵と一致しないようにする
    private fun wrongFrom(key: String, a: Attempt): String {
        val r = java.util.Random(a.seed.toLong())
        val candidate = when (a.wrong) {
            Wrong.RANDOM -> (1..(1 + r.nextInt(64))).map { urlSafe[r.nextInt(urlSafe.size)] }.joinToString("")
            Wrong.PREFIX -> key.take(r.nextInt(key.length)).ifEmpty { "x" }
            Wrong.EXTENDED -> key + urlSafe[r.nextInt(urlSafe.size)]
            Wrong.ONE_CHAR -> {
                val i = r.nextInt(key.length)
                val replacement = urlSafe.filter { it != key[i] }[r.nextInt(urlSafe.size - 1)]
                key.substring(0, i) + replacement + key.substring(i + 1)
            }
            Wrong.CASE -> key.map { if (it.isLowerCase()) it.uppercaseChar() else it.lowercaseChar() }.joinToString("")
                .takeIf { it != key } ?: (key + "A")
            Wrong.EMPTY -> ""
            // 制御文字を含む任意の ASCII。改行は要求の形そのものを変えるので空白にしておく
            Wrong.PRINTABLE -> a.printable.map { if (it == '\r' || it == '\n') ' ' else it }.joinToString("")
        }
        // ヘッダは前後の空白を落として比べ、クエリは & で区切って読むので、どちらで読んでも合鍵にならないようにする
        val readsAsKey = candidate.trim() == key || candidate.substringBefore('&') == key
        return if (readsAsKey) "x$candidate" else candidate
    }

    private inline fun withServer(key: String, noinline isLocalPeer: ((InetAddress) -> Boolean)?, block: (Int) -> Unit) {
        val root: File = Files.createTempDirectory("contextcap-remote-prop").toFile()
        File(root, "2026-06-01").mkdirs()
        File(root, "2026-06-01/120000_000.jpg").writeBytes(ByteArray(10))
        val port = ServerSocket(0).use { it.localPort }
        val server = if (isLocalPeer == null) {
            RemoteServer(root, port, { loopback }, key)
        } else {
            RemoteServer(root, port, { loopback }, key, isLocalPeer)
        }
        try {
            server.start()
            val deadline = System.currentTimeMillis() + 5_000
            while (server.boundAddress == null && System.currentTimeMillis() < deadline) Thread.sleep(10)
            assertEquals(loopback, server.boundAddress)
            block(port)
        } finally {
            server.shutdown()
            root.deleteRecursively()
        }
    }

    /// 生のソケットで 1 要求を送り、状態行の番号を返す。ヘッダは書いたとおりに送る
    private fun request(port: Int, target: String, header: String?): Int {
        Socket("127.0.0.1", port).use { s ->
            s.soTimeout = 5_000
            val sb = StringBuilder("GET $target HTTP/1.1\r\nHost: x\r\n")
            header?.let { sb.append(it).append("\r\n") }
            sb.append("\r\n")
            s.getOutputStream().write(sb.toString().toByteArray(Charsets.ISO_8859_1))
            val line = s.getInputStream().bufferedReader(Charsets.ISO_8859_1).readLine()
                ?: error("応答が無い: $target")
            return line.split(' ')[1].toInt()
        }
    }
}
