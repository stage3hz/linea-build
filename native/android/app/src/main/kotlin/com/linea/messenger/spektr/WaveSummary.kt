package com.linea.messenger.spektr

import kotlin.math.max
import kotlin.math.min

/** Pure sample reduction. No Canvas, animation, playhead or touch state leaves Kotlin. */
internal class WaveSummary(val bars: DoubleArray, val loudest: Double) {
  companion object {
    fun kotlinBars(samples: List<Double>, count: Int): WaveSummary {
      val bars = DoubleArray(count)
      for ((index, sample) in samples.withIndex()) {
        val slot = min(count - 1, (index.toLong() * count / samples.size).toInt())
        bars[slot] = max(bars[slot], sample)
      }
      return WaveSummary(bars, max(0.0001, bars.maxOrNull() ?: 0.0))
    }

    /** Called only by the preview's worker or a stand-alone check. */
    fun nativeBars(samples: DoubleArray, count: Int): WaveSummary? {
      if (count !in 1..4096 || samples.size !in 1..65536) return null
      val bars = DoubleArray(count)
      val peak = SpektrNative.bars(samples, bars)
      return if (peak > 0) WaveSummary(bars, peak) else null
    }
  }
}
