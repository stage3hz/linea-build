package com.linea.messenger.spektr

import android.app.Activity
import android.app.Instrumentation
import android.os.Bundle
import android.os.Debug
import android.os.SystemClock
import com.linea.messenger.BuildConfig
import com.linea.messenger.attachments.PhotoPixels
import com.linea.messenger.attachments.PixelImage
import java.io.File
import kotlin.random.Random

/** Dedicated bench APK. Does not launch the main activity, connect or use account data. */
class SpektrProbe : Instrumentation() {
    private lateinit var task: String
    private var single = false
    @Volatile private var sink: Any? = null

    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        task = arguments?.getString("task") ?: ""
        single = arguments?.getString("single") == "true"
        start()
    }

    override fun onStart() {
        val result = Bundle()
        try {
            check(targetContext.packageName.endsWith(".spektrbench"))
            result.putString("stream", (if (single) "ANDROID_SINGLE " else "ANDROID_DEVICE ") + runTrial())
            finish(Activity.RESULT_OK, result)
        } catch (e: Throwable) {
            result.putString("stream", "SPEKTR_FAILED " + e.stackTraceToString())
            finish(Activity.RESULT_CANCELED, result)
        }
    }

    private fun highWaterKiB(): Long = File("/proc/self/status").useLines { seq ->
        seq.first { it.startsWith("VmHWM:") }.substringAfter(':').trim().substringBefore(' ').toLong()
    }

    private fun runTrial(): String {
        val native = BuildConfig.SPEKTR_PHOTO
        check(BuildConfig.SPEKTR_LUMA == native && BuildConfig.SPEKTR_WAVE == native)
        if (native) check(SpektrNative.available())
        val random = Random(501)
        val work: () -> Any
        val batch = if (task.startsWith("wave")) 32 else 1
        val checksum: () -> Int
        when (task) {
            "photo2", "photo4", "document" -> {
                val scale = if (task == "photo4") 4 else 2
                val width = if (task == "document") 1024 else 1280 / scale
                val height = if (task == "document") 768 else 960 / scale
                val input = PixelImage(width, height, IntArray(width * height) { random.nextInt() })
                work = if (task == "document") { { PhotoPixels.document(input, true).pixels } }
                       else { { PhotoPixels.upscale(input, scale).pixels } }
                checksum = { (sink as IntArray).contentHashCode() }
            }
            "wave" -> {
                val samples = List(20_000) { random.nextDouble() }
                work = if (native) { { checkNotNull(WaveSummary.nativeBars(samples.toDoubleArray(),104)).bars } }
                       else { { WaveSummary.kotlinBars(samples,104).bars } }
                checksum = { (sink as DoubleArray).contentHashCode() }
            }
            "waveDraft" -> {
                val parts = List(2) { List(10000) { random.nextDouble() } }
                work = if (native) { {
                    val levels = WaveLevels.draft(parts) { it }
                    checkNotNull(WaveLevels.snapshot(levels).nativeBars(104)).bars
                } } else { { WaveSummary.kotlinBars(parts.flatMap { it },104).bars } }
                checksum = { (sink as DoubleArray).contentHashCode() }
            }
            else -> error("Unknown operation")
        }

        // The input and VM exist before the first measurement. Do not force a collection.
        fun collections() = Debug.getRuntimeStat("art.gc.gc-count")?.toLongOrNull() ?: -1L
        val gcBefore = collections()
        val start = highWaterKiB()
        if (single) {
            val t = SystemClock.elapsedRealtimeNanos()
            sink = work()
            val ns = SystemClock.elapsedRealtimeNanos() - t
            val peak = highWaterKiB()
            return "task=$task candidate=$native oneNs=$ns startHwmKiB=$start peakHwmKiB=$peak " +
                "gcStart=$gcBefore gcEnd=${collections()} checksum=${checksum()}"
        }
        val values = LongArray(13)
        repeat(5) { repeat(batch) { sink = work() } }
        for (i in values.indices) {
            val t = SystemClock.elapsedRealtimeNanos()
            repeat(batch) { sink = work() }
            values[i] = (SystemClock.elapsedRealtimeNanos()-t)/batch
        }
        values.sort()
        val hwm = highWaterKiB()
        val javaHeap = Runtime.getRuntime().let { it.totalMemory() - it.freeMemory() }
        val nativeHeap = Debug.getNativeHeapAllocatedSize()
        return "task=$task candidate=$native batch=$batch warmup=5 rounds=13 medianNs=${values[6]} " +
            "p90Ns=${values[11]} startHwmKiB=$start peakHwmKiB=$hwm javaHeapB=$javaHeap " +
            "nativeHeapB=$nativeHeap gcStart=$gcBefore gcEnd=${collections()} checksum=${checksum()}"
    }
}
