#include <jni.h>
#include "Invizent.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <memory>
#include <new>

// ArrayRegion copies bounded strips. Never hold a managed array pinned while running a filter.
// Two original rows on either side give the identical four-row interpolation window at seams.
namespace {
constexpr int kMaxOutput = 8'000'000;
constexpr int kStripOutput = 65'536;
constexpr int kLumaPixels = 16'384;
static_assert(sizeof(jint) == sizeof(uint32_t) && sizeof(jbyte) == sizeof(uint8_t));
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_linea_messenger_spektr_SpektrNative_upscale0(
    JNIEnv* env, jclass, jintArray src, jintArray dst, jint w, jint h, jint scale) {
    if (!src || !dst || env->IsSameObject(src, dst) || (scale != 2 && scale != 4) ||
        w < 1 || h < 1 || w > kMaxOutput || h > kMaxOutput) return JNI_FALSE;
    const int64_t n = int64_t(w) * h, outputSize = n * scale * scale;
    if (outputSize > kMaxOutput || env->GetArrayLength(src) != n ||
        env->GetArrayLength(dst) != outputSize) return JNI_FALSE;

    const int perRow = w * scale * scale;
    const int chunk = kStripOutput / perRow - 4;
    if (chunk <= 0) return JNI_FALSE; // Extra-wide input stays in Kotlin.
    const int maxRows = std::min(h, chunk + 4);
    std::unique_ptr<jint[]> input(new (std::nothrow) jint[w * maxRows]);
    std::unique_ptr<jint[]> output(new (std::nothrow) jint[perRow * maxRows]);
    if (!input || !output) return JNI_FALSE;
    for (int first = 0; first < h; first += chunk) {
        const int stop = std::min(h, first + chunk);
        const int start = std::max(0, first - 2);
        const int rows = std::min(h, stop + 2) - start;
        env->GetIntArrayRegion(src, start * w, rows * w, input.get());
        if (env->ExceptionCheck()) return JNI_FALSE;
        int64_t written = 0;
        if (spektr_upscale(reinterpret_cast<const uint32_t*>(input.get()), rows * w,
                          reinterpret_cast<uint32_t*>(output.get()), rows * perRow,
                          w, rows, scale, &written) != 0 || written != rows * perRow) return JNI_FALSE;
        env->SetIntArrayRegion(dst, first * perRow, (stop - first) * perRow,
                               output.get() + (first - start) * perRow);
        if (env->ExceptionCheck()) return JNI_FALSE;
    }
    return JNI_TRUE;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_linea_messenger_spektr_SpektrNative_luma0(JNIEnv* env, jclass, jintArray src, jbyteArray dst) {
    if (!src || !dst) return JNI_FALSE;
    const int n = env->GetArrayLength(src);
    if (n <= 0 || n > kMaxOutput || env->GetArrayLength(dst) != n) return JNI_FALSE;
    const int chunk = std::min(n, kLumaPixels);
    std::unique_ptr<jint[]> in(new (std::nothrow) jint[chunk]);
    std::unique_ptr<jbyte[]> out(new (std::nothrow) jbyte[chunk]);
    if (!in || !out) return JNI_FALSE;
    for (int i = 0; i < n; i += chunk) {
        const int size = std::min(n - i, chunk);
        env->GetIntArrayRegion(src, i, size, in.get());
        if (env->ExceptionCheck()) return JNI_FALSE;
        int64_t written = 0;
        if (spektr_luma(reinterpret_cast<const uint32_t*>(in.get()), size,
                        reinterpret_cast<uint8_t*>(out.get()), size, &written) != 0 || written != size)
            return JNI_FALSE;
        env->SetByteArrayRegion(dst, i, size, out.get());
        if (env->ExceptionCheck()) return JNI_FALSE;
    }
    return JNI_TRUE;
}

extern "C" JNIEXPORT jdouble JNICALL
Java_com_linea_messenger_spektr_SpektrNative_bars0(JNIEnv* env, jclass, jdoubleArray src, jdoubleArray dst) {
    if (!src || !dst || env->IsSameObject(src, dst)) return -1;
    const int n = env->GetArrayLength(src), count = env->GetArrayLength(dst);
    if (n <= 0 || n > 65'536 || count < 1 || count > 4096) return -1;
    std::unique_ptr<double[]> in(new (std::nothrow) double[n]);
    std::unique_ptr<double[]> out(new (std::nothrow) double[count]);
    if (!in || !out) return -1;
    env->GetDoubleArrayRegion(src, 0, n, in.get());
    if (env->ExceptionCheck()) return -1;
    for (int i = 0; i < n; ++i) if (!(in[i] >= 0 && in[i] <= 1)) return -1;
    double peak = 0;
    if (spektr_wavebars(in.get(), n, out.get(), count, &peak) != 0 || !(peak > 0 && peak <= 1)) return -1;
    env->SetDoubleArrayRegion(dst, 0, count, out.get());
    return env->ExceptionCheck() ? -1 : peak;
}

extern "C" JNIEXPORT jint JNICALL
Java_com_linea_messenger_spektr_SpektrNative_choose0(JNIEnv* env, jclass, jdoubleArray times, jint current) {
    if (!times) return -2;
    const int n = env->GetArrayLength(times);
    std::array<double,64> ms{};
    if (n < 1 || n > int(ms.size()) || current < -1 || current >= n) return -2;
    env->GetDoubleArrayRegion(times, 0, n, ms.data());
    if (env->ExceptionCheck()) return -2;
    for (int k = 0; k < n; ++k)
        if (!(ms[k] == -1 || (ms[k] >= 0 && std::isfinite(ms[k])))) return -2;
    int64_t selected = -2;
    if (spektr_choose(ms.data(), n, current, &selected) != 0 || selected < -1 || selected >= n) return -2;
    return static_cast<jint>(selected);
}
