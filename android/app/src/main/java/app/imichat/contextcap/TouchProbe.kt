package app.imichat.contextcap

import android.accessibilityservice.AccessibilityService
import android.annotation.SuppressLint
import android.graphics.PixelFormat
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import java.io.File
import java.util.Date
import java.util.concurrent.Executors

/// 段1の計測用（一時的なもの。段2で置き換える）。
/// 「指が触れた」信号の候補を 1 秒ごとに数え、`<day>/touchprobe.jsonl` に書く。
/// 書くのは候補名と回数だけ。座標・イベントの中身（text 等）は書かない。
///
/// 候補:
/// - outA: TYPE_ACCESSIBILITY_OVERLAY の 1px 窓（NOT_TOUCHABLE | NOT_FOCUSABLE | WATCH_OUTSIDE_TOUCH）の ACTION_OUTSIDE
/// - outB: 1px 窓（NOT_FOCUSABLE | NOT_TOUCH_MODAL | WATCH_OUTSIDE_TOUCH）の ACTION_OUTSIDE
/// - outA0 / outB0: そのうち座標が (0,0) だった回数（別 UID の窓では座標が消されるはず）
/// - ev_*: AccessibilityEvent の種類ごとの回数。scrolled / contentChanged は陰性対照
class TouchProbe(private val service: AccessibilityService, private val root: File) {

    private val handler = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private val windowManager = service.getSystemService(WindowManager::class.java)
    private val views = mutableListOf<View>()

    private var bucketSec = -1L
    private val counts = linkedMapOf<String, Int>()

    private val flusher = object : Runnable {
        override fun run() {
            flushIfStale(System.currentTimeMillis() / 1000)
            handler.postDelayed(this, 1000)
        }
    }

    fun start() {
        addOverlay(
            "outA",
            WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH,
        )
        addOverlay(
            "outB",
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH,
        )
        count("probeStart")
        handler.postDelayed(flusher, 1000)
    }

    fun stop() {
        handler.removeCallbacks(flusher)
        views.forEach { runCatching { windowManager.removeView(it) } }
        views.clear()
        flushIfStale(Long.MAX_VALUE)
        io.shutdown()
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun addOverlay(name: String, flags: Int) {
        val view = View(service)
        view.setOnTouchListener { _, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_OUTSIDE -> {
                    count(name)
                    if (e.x == 0f && e.y == 0f) count("${name}0")
                }
                MotionEvent.ACTION_DOWN -> count("${name}_down")
            }
            false
        }
        val params = WindowManager.LayoutParams(
            1, 1,
            WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            flags,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            x = 0
            y = 0
        }
        runCatching { windowManager.addView(view, params) }
            .onSuccess { views += view }
            .onFailure { count("${name}_addFailed") }
    }

    fun onEvent(event: AccessibilityEvent) {
        val name = when (event.eventType) {
            AccessibilityEvent.TYPE_TOUCH_INTERACTION_START -> "ev_touchStart"
            AccessibilityEvent.TYPE_TOUCH_INTERACTION_END -> "ev_touchEnd"
            AccessibilityEvent.TYPE_GESTURE_DETECTION_START -> "ev_gestureStart"
            AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_START -> "ev_exploreStart"
            AccessibilityEvent.TYPE_VIEW_CLICKED -> "ev_clicked"
            AccessibilityEvent.TYPE_VIEW_LONG_CLICKED -> "ev_longClicked"
            AccessibilityEvent.TYPE_VIEW_SCROLLED -> "ev_scrolled"
            AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED -> "ev_contentChanged"
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED -> "ev_stateChanged"
            AccessibilityEvent.TYPE_WINDOWS_CHANGED -> "ev_windowsChanged"
            else -> "ev_other"
        }
        count(name)
    }

    fun mark(name: String) = count(name)

    private fun count(name: String) {
        val sec = System.currentTimeMillis() / 1000
        flushIfStale(sec)
        bucketSec = sec
        counts[name] = (counts[name] ?: 0) + 1
    }

    private fun flushIfStale(nowSec: Long) {
        if (bucketSec < 0 || nowSec == bucketSec || counts.isEmpty()) return
        val date = Date(bucketSec * 1000)
        val stem = CaptureFile.timeStem(date)
        val body = counts.entries.joinToString(",") { "\"${it.key}\":${it.value}" }
        val line = """{"t":"$stem",$body}"""
        val dayDir = File(root, CaptureFile.dayDirName(date))
        counts.clear()
        bucketSec = -1
        io.execute {
            runCatching {
                dayDir.mkdirs()
                File(dayDir, FILE_NAME).appendText(line + "\n")
            }
        }
    }

    companion object {
        const val FILE_NAME = "touchprobe.jsonl"

        const val EVENT_TYPES =
            AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED or
                AccessibilityEvent.TYPE_TOUCH_INTERACTION_START or
                AccessibilityEvent.TYPE_TOUCH_INTERACTION_END or
                AccessibilityEvent.TYPE_GESTURE_DETECTION_START or
                AccessibilityEvent.TYPE_TOUCH_EXPLORATION_GESTURE_START or
                AccessibilityEvent.TYPE_VIEW_CLICKED or
                AccessibilityEvent.TYPE_VIEW_LONG_CLICKED or
                AccessibilityEvent.TYPE_VIEW_SCROLLED or
                AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED or
                AccessibilityEvent.TYPE_WINDOWS_CHANGED
    }
}
