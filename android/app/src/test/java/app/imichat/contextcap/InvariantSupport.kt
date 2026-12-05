package app.imichat.contextcap

import kotlinx.coroutines.runBlocking

/// JUnit4 の @Test は戻り値が void でないと拒まれるので、kotest-property の checkAll をここで包む
fun invariantProperty(block: suspend () -> Unit) {
    runBlocking { block() }
}
