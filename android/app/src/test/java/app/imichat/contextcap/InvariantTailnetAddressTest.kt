package app.imichat.contextcap

import io.kotest.property.Arb
import io.kotest.property.PropTestConfig
import io.kotest.property.arbitrary.bind
import io.kotest.property.arbitrary.boolean
import io.kotest.property.arbitrary.byteArray
import io.kotest.property.arbitrary.choice
import io.kotest.property.arbitrary.constant
import io.kotest.property.arbitrary.int
import io.kotest.property.arbitrary.list
import io.kotest.property.arbitrary.map
import io.kotest.property.checkAll
import java.net.Inet4Address
import java.net.Inet6Address
import java.net.InetAddress
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/// TailnetAddress.pick の不変条件（docs/invariants.md の S 節）。
/// 待ち受けるのは「Tailscale の IPv6（fd7a:115c:a1e0::/48）を持つインターフェースの、100.64.0.0/10 の IPv4」だけ
class InvariantTailnetAddressTest {
    private val tailscaleV6 = InetAddress.getByName("fd7a:115c:a1e0::1")

    private fun v4(a: Int, b: Int, c: Int = 1, d: Int = 2) =
        InetAddress.getByAddress(byteArrayOf(a.toByte(), b.toByte(), c.toByte(), d.toByte()))

    /// S5（全数）: 先頭 2 オクテットの 65,536 通りで、拾うのは 100.64〜100.127 だけ
    @Test
    fun `S5 拾う IPv4 は 100_64_0_0／10 だけ（先頭 2 オクテット全数）`() {
        for (a in 0..255) for (b in 0..255) {
            val got = TailnetAddress.pick(listOf(TailnetAddress.Interface("tun0", listOf(tailscaleV6, v4(a, b)))))
            assertEquals(a == 100 && b in 64..127, got != null, "$a.$b")
        }
    }

    private val v6 = Arb.choice(
        Arb.constant(tailscaleV6),
        // fd7a:115c:a1e0 の 1 バイトだけ変えたもの（境目）
        Arb.bind(Arb.int(0, 5), Arb.int(0, 255)) { i, v ->
            val bytes = tailscaleV6.address.copyOf()
            bytes[i] = v.toByte()
            InetAddress.getByAddress(bytes)
        },
        Arb.byteArray(Arb.constant(16), Arb.int(-128, 127).map { it.toByte() }).map { InetAddress.getByAddress(it) },
    )
    private val v4s = Arb.choice(
        Arb.bind(Arb.int(60, 130), Arb.int(0, 255)) { b, c -> v4(100, b, c) },
        Arb.byteArray(Arb.constant(4), Arb.int(-128, 127).map { it.toByte() }).map { InetAddress.getByAddress(it) },
    )
    private val ifaces = Arb.list(
        Arb.bind(Arb.list(Arb.choice(v6, v4s), 0..4), Arb.boolean()) { addrs, _ -> TailnetAddress.Interface("if", addrs) },
        0..4,
    )

    private fun isTailscaleV6(a: InetAddress) = a is Inet6Address &&
        a.address.copyOfRange(0, 6).contentEquals(tailscaleV6.address.copyOfRange(0, 6))

    /// S6: 返すアドレスは、Tailscale の IPv6 を持つインターフェースに付いた 100.64.0.0/10 の IPv4。
    /// そういうアドレスがあれば null を返さない
    @Test
    fun `S6 返すのは Tailscale のインターフェースの CGNAT の IPv4 だけ`() = invariantProperty {
        var found = 0
        checkAll(PropTestConfig(iterations = 5_000), ifaces) { list ->
            val got = TailnetAddress.pick(list)
            val candidates = list.filter { it.addresses.any(::isTailscaleV6) }.flatMap { it.addresses }
                .filter { it is Inet4Address && (it.address[0].toInt() and 0xFF) == 100 && (it.address[1].toInt() and 0xFF) in 64..127 }
            if (got == null) {
                assertTrue(candidates.isEmpty())
            } else {
                found++
                assertTrue(got in candidates)
            }
        }
        assertTrue(found > 0)
    }
}
