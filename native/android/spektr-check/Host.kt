import com.linea.messenger.BuildConfig
import com.linea.messenger.attachments.PhotoPixels
import com.linea.messenger.attachments.PixelImage
import com.linea.messenger.spektr.SpektrNative
import com.linea.messenger.spektr.WaveLevels
import com.linea.messenger.spektr.WaveSummary
import com.linea.core.servers.ServerListRules
import java.lang.management.ManagementFactory
import java.io.File
import kotlin.random.Random

private fun pixels(w: Int, h: Int): PixelImage {
    val r = Random(501)
    return PixelImage(w,h,IntArray(w*h) { r.nextInt() })
}
private fun flags(enabled: Boolean) {
    BuildConfig.SPEKTR_PHOTO = enabled
    BuildConfig.SPEKTR_LUMA = enabled
}

private fun verifyDraft(fallback: Boolean) {
    val random = Random(831)
    for (n in listOf(0,1023,1024,20000,65536,65537)) {
        val parts = listOf(MutableList(n/3) { random.nextDouble() }, MutableList(n-n/3) { random.nextDouble() })
        val flat = parts.flatMap { it }
        val packed = WaveLevels.draft(parts) { it }
        check(packed == flat && (packed is WaveLevels) == (n in 1024..65536))
        if (packed !is WaveLevels) continue
        val separate = WaveLevels.snapshot(parts.first())
        parts.first().clear()
        check(packed == flat && separate == flat.take(n/3))
        for (width in listOf(104,207)) {
            val input = WaveLevels.snapshot(packed)
            check(input === packed)
            val before = WaveSummary.kotlinBars(flat,width)
            val result = input.nativeBars(width)
            check((result == null) == fallback)
            val after = result ?: WaveSummary.kotlinBars(packed,width)
            check(before.bars.contentEquals(after.bars) && before.loudest == after.loudest)
        }
    }
}

private fun verify(fallback: Boolean) {
    check(SpektrNative.available() != fallback)
    verifyDraft(fallback)
    val random = Random(123)
    var total=0
    for (scale in listOf(2,4)) for ((w,h) in listOf(1 to 1, 2 to 5, 127 to 37, 129 to 250, 320 to 121, 512 to 5)) {
        val src = pixels(w,h)
        flags(false)
        val before = PhotoPixels.upscale(src,scale)
        val scratch = IntArray(before.pixels.size)
        check(SpektrNative.upscale(src.pixels,scratch,w,h,scale) != fallback)
        if (!fallback) check(scratch.contentEquals(before.pixels))
        flags(true)
        check(before.pixels.contentEquals(PhotoPixels.upscale(src,scale).pixels))
        total += before.pixels.size
    }
    check(!SpektrNative.upscale(intArrayOf(1),IntArray(3),1,1,2))
    check(!SpektrNative.upscale(intArrayOf(1),IntArray(9),1,1,3))
    check(!SpektrNative.luma(IntArray(5),ByteArray(2)))
    val doc = pixels(301,151)
    check(SpektrNative.luma(doc.pixels, ByteArray(doc.pixels.size)) != fallback)
    for (bw in listOf(true,false)) {
        flags(false)
        val before = PhotoPixels.document(doc,bw)
        flags(true)
        check(before.pixels.contentEquals(PhotoPixels.document(doc,bw).pixels))
    }
    for (n in listOf(1,59,600,1024,20000,65536)) {
        val samples = List(n) { random.nextDouble() }
        val before = WaveSummary.kotlinBars(samples,104)
        val actual = WaveSummary.nativeBars(samples.toDoubleArray(),104)
        if (fallback) check(actual == null)
        else check(actual != null && actual.loudest == before.loudest && before.bars.contentEquals(actual.bars))
    }
    check(SpektrNative.bars(doubleArrayOf(Double.NaN),DoubleArray(1)) < 0)
    val levels = listOf(null,0L,40L,60L,61L,100L,139L,140L,141L,200L)
    var count=0
    for (a in levels) for (b in levels) for (c in levels) {
        val times=linkedMapOf("A" to a,"B" to b,"C" to c)
        for (now in listOf(null,"A","B","C")) {
            val result = ServerListRules.chooseMeasured(now,times) { t, i ->
                SpektrNative.choose(t,i).also { check((it == -2) == fallback) }
            }
            check(result == ServerListRules.chooseServer(now,times))
            count++
        }
    }
    println("ANDROID_HOST_VERIFY fallback=$fallback pixels=$total routeCases=$count PASS")
}

@Volatile private var sink: Any? = null
private fun bench(task: String, enabled: Boolean) {
    flags(enabled)
    val n = when(task) { "wave", "waveDraft" -> 40; "route" -> 10_000; else -> 1 }
    val op: () -> Any?
    when(task) {
        "photo2", "photo4" -> {
            val scale = if (task=="photo2") 2 else 4
            val src = pixels(1280/scale,960/scale)
            op = { PhotoPixels.upscale(src,scale).pixels }
        }
        "document" -> {
            val src = pixels(1024,768)
            op = { PhotoPixels.document(src,true).pixels }
        }
        "wave" -> {
            val r = Random(831)
            val levels = List(20000) { r.nextDouble() }
            op = if (enabled) { { checkNotNull(WaveSummary.nativeBars(levels.toDoubleArray(),104)).bars } }
                 else { { WaveSummary.kotlinBars(levels,104).bars } }
        }
        "waveDraft" -> {
            val r = Random(831)
            val parts = List(2) { List(10000) { r.nextDouble() } }
            op = if (enabled) { {
                val levels = WaveLevels.draft(parts) { it }
                checkNotNull(WaveLevels.snapshot(levels).nativeBars(104)).bars
            } } else { { WaveSummary.kotlinBars(parts.flatMap { it },104).bars } }
        }
        "route" -> {
            val rank: ((DoubleArray,Int) -> Int)? = if(enabled) SpektrNative::choose else null
            val ms = linkedMapOf("A" to 450L,"B" to 95L,"C" to null)
            op = { ServerListRules.chooseMeasured("A",ms,rank) }
        }
        else -> error("unknown task")
    }
    if (enabled) check(SpektrNative.available())
    val bean = ManagementFactory.getThreadMXBean() as com.sun.management.ThreadMXBean
    check(bean.isThreadAllocatedMemorySupported)
    bean.isThreadAllocatedMemoryEnabled = true
    BuildConfig.SPEKTR_BENCH = true
    val times = LongArray(13)
    val allocated = LongArray(times.size)
    val startMem = peak()
    repeat(5) { repeat(n) { sink=op() } }
    repeat(times.size) { i ->
        val before = bean.currentThreadAllocatedBytes
        val start = System.nanoTime()
        repeat(n) { sink=op() }
        times[i] = (System.nanoTime()-start)/n
        allocated[i] = (bean.currentThreadAllocatedBytes-before)/n
    }
    val endMem = peak()
    times.sort()
    allocated.sort()
    println("ANDROID_HOST task=$task candidate=$enabled warmup=5 rounds=13 batch=$n medianNs=${times[6]} p90Ns=${times[11]} allocatedJvmB=${allocated[6]} startHwmKiB=$startMem peakHwmKiB=$endMem")
}

private fun peak(): Long = File("/proc/self/status").useLines { seq ->
    seq.first { it.startsWith("VmHWM:") }.substringAfter(':').trim().substringBefore(' ').toLong()
}

fun main(args:Array<String>) {
    when(args[0]) {
        "fallback" -> verify(true)
        "check" -> verify(false)
        else -> bench(args[0],args[1]=="spektr")
    }
}
