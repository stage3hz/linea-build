package com.linea.messenger.spektr

import kotlin.math.max
import kotlin.math.min

/** Frozen preview samples. The worker borrows the storage read-only, even across resizes. */
internal class WaveLevels private constructor(private val data: DoubleArray) :
    AbstractList<Double>(), java.util.RandomAccess {
  override val size: Int get() = data.size
  override fun get(index: Int): Double = data[index]
  fun nativeBars(count: Int) = WaveSummary.nativeBars(data, count)

  // Avoid boxing each sample if a frame arrives before the worker finishes.
  fun kotlinBars(count: Int): WaveSummary {
    val bars = DoubleArray(count)
    for (i in data.indices) {
      val slot = i * count / data.size // <= 65,535 * 4,096 for preview sizes
      bars[slot] = max(bars[slot], data[i])
    }
    return WaveSummary(bars, max(0.0001, bars.maxOrNull() ?: 0.0))
  }

  companion object {
    fun <T> draft(parts: List<T>, levels: (T) -> List<Double>): List<Double> {
      val size = parts.sumOf { levels(it).size.toLong() }
      if (size !in 1024L..65536L) return parts.flatMap(levels)
      val data = DoubleArray(size.toInt())
      var index = 0
      for (part in parts) for (value in levels(part)) data[index++] = value
      return WaveLevels(data)
    }

    fun snapshot(samples: List<Double>): WaveLevels =
      samples as? WaveLevels ?: WaveLevels(samples.toDoubleArray())
  }
}

/** Pure sample reduction. No Canvas, animation, playhead or touch state leaves Kotlin. */
internal class WaveSummary(val bars: DoubleArray, val loudest: Double) {
  companion object {
    fun kotlinBars(samples: List<Double>, count: Int): WaveSummary {
      if (samples is WaveLevels && count in 1..4096) return samples.kotlinBars(count)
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
