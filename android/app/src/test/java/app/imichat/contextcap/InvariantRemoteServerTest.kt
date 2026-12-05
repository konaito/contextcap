package app.imichat.contextcap

import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.element
import io.kotest.property.arbitrary.list
import io.kotest.property.arbitrary.long
import io.kotest.property.arbitrary.map
import io.kotest.property.arbitrary.orNull
import io.kotest.property.checkAll
import java.io.File
import java.net.InetAddress
import java.net.Socket
import java.nio.file.Files
import java.security.MessageDigest
import java.security.SecureRandom
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/// RemoteServer と合鍵の不変条件（docs/invariants.md の S 節）。
/// 「同じ端末からの接続は 403」は 2026-10-22 に直した件なので cc-bugprop の範囲。
class InvariantRemoteServerTest {
    private val base: File = Files.createTempDirectory("inv-remote").toFile()
    private val root = File(base, "root").apply { mkdirs() }
    private val outside = File(base, "outside").apply { mkdirs() }
    private val loopback: InetAddress = InetAddress.getByName("127.0.0.1")
    private val token = "inv-token"
    private var server: RemoteServer? = null

    init {
        File(root, "2026-10-21").mkdirs()
        File(root, "2026-10-21/120000_000.jpg").writeBytes(ByteArray(7))
        File(root, "2026-10-21/120010_000.jpg.tmp").writeBytes(ByteArray(3))
        File(root, "2026-10-21/ocr.jsonl").writeText("{}\n")
        File(outside, "secret.txt").writeText("secret")
        // root の中から外を指すリンク
        Files.createSymbolicLink(File(root, "link").toPath(), outside.toPath())
        Files.createSymbolicLink(File(root, "2026-10-21/up").toPath(), base.toPath())
    }

    @AfterTest
    fun cleanup() {
        server?.shutdown()
        base.deleteRecursively()
    }

    private val segments = Arb.element(
        "", ".", "..", "...", "%2e", "%2e%2e", "%2F", "2026-10-21", "120000_000.jpg",
        "120010_000.jpg.tmp", "ocr.jsonl", "link", "up", "secret.txt", "root", "outside", "a b", "~", "\\..",
    )
    private val paths = Arb.list(segments, 0..6).map { "/" + it.joinToString("/") }

    @Test
    fun `S1 resolve が返すのは root の下の、tmp でないものだけ`() = invariantProperty {
        val s = RemoteServer(root, 0, { loopback }, token, isLocalPeer = { false })
        server = s
        val rootCanonical = root.canonicalFile
        checkAll(PropTestConfig(iterations = 5_000), paths) { p ->
            val f = s.resolve(p) ?: return@checkAll
            val c = f.canonicalFile
            assertTrue(c == rootCanonical || c.path.startsWith(rootCanonical.path + File.separator), p)
            assertFalse(f.name.endsWith(".tmp"), p)
        }
    }

    private fun startOnLoopback(): Int {
        val port = java.net.ServerSocket(0).use { it.localPort }
        val s = RemoteServer(root, port, { loopback }, token, isLocalPeer = { false })
        server = s
        s.start()
        val deadline = System.currentTimeMillis() + 5_000
        while (s.boundAddress == null && System.currentTimeMillis() < deadline) Thread.sleep(20)
        assertEquals(loopback, s.boundAddress)
        return port
    }

    /// 木の中身（相対パス・種類・大きさ・中身のハッシュ）。リンクはたどらない
    private fun snapshot(): Map<String, String> =
        base.walkTopDown().onEnter { !Files.isSymbolicLink(it.toPath()) || it == base }.associate { f ->
            val rel = f.relativeTo(base).path
            rel to when {
                Files.isSymbolicLink(f.toPath()) -> "link:" + Files.readSymbolicLink(f.toPath())
                f.isDirectory -> "dir"
                else -> MessageDigest.getInstance("SHA-256").digest(f.readBytes()).joinToString("") { "%02x".format(it) }
            }
        }

    private fun request(port: Int, line: String, auth: String?): Int {
        Socket("127.0.0.1", port).use { s ->
            s.soTimeout = 5_000
            val head = buildString {
                append(line).append("\r\n")
                auth?.let { append("Authorization: ").append(it).append("\r\n") }
                append("Content-Length: 4\r\n\r\nbody")
            }
            s.getOutputStream().write(head.toByteArray(Charsets.ISO_8859_1))
            s.getOutputStream().flush()
            val status = s.getInputStream().bufferedReader(Charsets.ISO_8859_1).readLine() ?: return -1
            return status.split(' ').getOrNull(1)?.toIntOrNull() ?: -1
        }
    }

    /// S2: どんな要求を送っても木は変わらない（読み取り専用）。
    /// S3: 正しい合鍵が無い要求に 200 を返さない
    @Test
    fun `S2 S3 どの要求でも木は変わらず、合鍵なしでは 200 を返さない`() = invariantProperty {
        val port = startOnLoopback()
        val before = snapshot()
        val methods = Arb.element("GET", "HEAD", "PUT", "POST", "DELETE", "PATCH", "MOVE", "MKCOL", "get", "OPTIONS")
        val auths = Arb.element(
            "Bearer $token", "Bearer wrong", "bearer $token", "Bearer ", "Basic $token", "Bearer ${token}x",
        ).orNull(0.3)
        val queries = Arb.element("", "?token=$token", "?token=", "?x=1&token=$token", "?token=${token}x").orNull(0.2)
        var granted = 0
        checkAll(PropTestConfig(iterations = 300), methods, paths, auths, queries) { m, p, a, q ->
            val status = request(port, "$m $p${q ?: ""} HTTP/1.1", a)
            // サーバーはヘッダの値の前後の空白を落としてから `Bearer ` を探す。合鍵が空の
            // `Bearer ` は `Bearer` になって Bearer として扱われず、クエリの合鍵で判定される。
            // クエリに正しい合鍵があれば 200 で、正しい合鍵の無い要求に 200 を返したことにはならない。
            // 以前の期待値は空白を落とさずに比べていて、この入力で落ちた（seed 1880447176449979899 など）
            val h = a?.trim()
            val hasToken = (h != null && h.lowercase().startsWith("bearer ") && h.substring(7).trim() == token) ||
                (h == null || !h.lowercase().startsWith("bearer ")) &&
                (q ?: "").removePrefix("?").split('&').firstOrNull { it.startsWith("token=") }?.substringAfter('=') == token
            if (status == 200) {
                granted++
                assertTrue(hasToken, "$m $p$q auth=$a")
                assertTrue(m == "GET" || m == "HEAD")
            }
        }
        assertEquals(before, snapshot())
        // 生成器が 200 の分岐にも届いていること（素通りの試験にしない）
        assertTrue(granted > 0, "200 が 1 件も無い")
    }

    @Test
    fun `S4 合鍵は 43 文字の base64url で、URL にそのまま載る`() = invariantProperty {
        checkAll(PropTestConfig(iterations = 2_000), Arb.long(0, 1_000_000)) { seed ->
            val random = SecureRandom.getInstance("SHA1PRNG").apply { setSeed(seed) }
            val t = RemoteAccess.newToken(random)
            assertEquals(43, t.length)
            assertTrue(t.all { it in 'A'..'Z' || it in 'a'..'z' || it in '0'..'9' || it == '-' || it == '_' })
        }
    }
}
