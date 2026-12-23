#include "Reference.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <memory>
#include <utility>
#include <vector>

using I = int64_t;
using U = uint32_t;
using B = uint8_t;
static U channel(U p, int shift) { return (p >> shift) & 255; }
static U color(U a, U r, U g, U b) { return (a << 24) | (r << 16) | (g << 8) | b; }
static U level(double value) { return U(std::clamp(std::round(value), 0., 255.)); }
static double cubic(double x) {
    double t = std::abs(x);
    if (t <= 1) return (1.5*t - 2.5)*t*t + 1;
    if (t < 2) return ((-.5*t + 2.5)*t - 4)*t + 2;
    return 0;
}
static U bicubic(const U* img, I w, I h, double x, double y) {
    I ix = I(std::floor(x)), iy = I(std::floor(y));
    double a = 0, r = 0, g = 0, b = 0;
    for (I dy = -1; dy <= 2; ++dy) for (I dx = -1; dx <= 2; ++dx) {
        double weight = cubic(x - (ix+dx)) * cubic(y - (iy+dy));
        U p = img[std::clamp(iy+dy, I(0), h-1)*w + std::clamp(ix+dx, I(0), w-1)];
        double alpha = channel(p,24);
        a += alpha*weight;
        r += channel(p,16)*alpha*weight;
        g += channel(p,8)*alpha*weight;
        b += channel(p,0)*alpha*weight;
    }
    if (a <= .5) return 0;
    return color(level(a), level(r/a), level(g/a), level(b/a));
}
// PhotoPixels.upscaleSwift / PhotoPixels.upscale in Kotlin.
int original_upscale(const U* src, I n, U* dst, I m, I w, I h, I scale, I* written) noexcept {
    if ((scale!=2 && scale!=4) || n!=w*h || m!=n*scale*scale || m>8000000) return 1;
    for (I y=0; y<h*scale; ++y) for (I x=0; x<w*scale; ++x)
        dst[y*w*scale+x] = bicubic(src, w, h, (x+.5)/scale-.5, (y+.5)/scale-.5);
    *written=m;
    return 0;
}

// Independent optimized C++ control using SwiftControl.swift's separable
// integer arithmetic. Whole rows are buffered rather than 128-column tiles.
using Taps = std::array<I,4>;
static constexpr Taps two[]={{-72,888,232,-24},{-24,232,888,-72}};
static constexpr Taps four[]={{-49,987,93,-7},{-75,745,399,-45},{-45,399,745,-75},{-7,93,987,-49}};
static U component(I v, I div) { return v<=0 ? 0 : U(std::min(I(255), (v+div/2)/div)); }
int control_upscale(const U* src, I n, U* dst, I m, I w, I h, I scale, I* written) noexcept {
    if ((scale!=2 && scale!=4) || n!=w*h || m!=n*scale*scale || m>8000000) return 1;
    const auto* phases = scale==2 ? two : four;
    std::vector<Taps> row(w+4);
    for (I y=0; y<h*scale; ++y) {
        I pos = y + scale/2;
        auto& wy = phases[pos%scale];
        I first = pos/scale - 2;
        std::array<const U*,4> rows{};
        for (I k=0;k<4;++k) rows[k]=src+std::clamp(first+k,I(0),h-1)*w;
        for (I x=0;x<w;++x) {
            Taps v{};
            for (I k=0;k<4;++k) {
                U p=rows[k][x];
                I a=I(p>>24)*wy[k];
                v[0]+=a; v[1]+=channel(p,16)*a; v[2]+=channel(p,8)*a; v[3]+=channel(p,0)*a;
            }
            row[x+2]=v;
        }
        row[0]=row[1]=row[2]; row[w+3]=row[w+2]=row[w+1];
        for (I x=0;x<w*scale;++x) {
            I q = x + scale/2;
            auto& wx = phases[q%scale];
            auto dot=[&](I ch) {
                I value=0;
                for (I k=0;k<4;++k) value+=wx[k]*row[q/scale+k][ch];
                return value;
            };
            I a=dot(0);
            dst[y*w*scale+x]=a<=524288 ? 0 : color(component(a,1048576),component(dot(1),a),
                                                     component(dot(2),a),component(dot(3),a));
        }
    }
    *written=m;
    return 0;
}

// Monochrome preprocessing only. The original creates the full opaque image.
static U background(U p) {
    U a=channel(p,24);
    auto blend=[=](int shift) { return (channel(p,shift)*a + 255*(255-a)+127)/255; };
    return color(255,blend(16),blend(8),blend(0));
}
static B gray(U p) { return B((channel(p,16)*77+channel(p,8)*150+channel(p,0)*29+128)/256); }
int original_luma(const U* src, I n, B* dst, I m, I* written) noexcept {
    if (m!=n) return 1;
    std::unique_ptr<U[]> image(new U[n]);
    for (I i=0;i<n;++i) image[i]=background(src[i]);
    for (I i=0;i<n;++i) dst[i]=gray(image[i]);
    *written=m;
    return 0;
}
int control_luma(const U* src, I n, B* dst, I m, I* written) noexcept {
    if (m!=n) return 1;
    for (I i=0;i<n;++i) {
        U p=src[i], a=p>>24, white=255*(255-a)+127;
        U r=(channel(p,16)*a+white)/255, g=(channel(p,8)*a+white)/255, b=(channel(p,0)*a+white)/255;
        dst[i]=B((r*77+g*150+b*29+128)/256);
    }
    *written=m;
    return 0;
}

// RecordParts: amplitude bars only, no drawing. The optimized control
// groups by each bar's exclusive end (ceiling) as in WaveStudy.swift.
int original_wavebars(const double* src, I n, double* dst, I count, double* loud) noexcept {
    if (count<=0) return 1;
    std::fill_n(dst,count,0.);
    for (I i=0;i<n;++i) {
        I slot=std::min(count-1, i*count/n);
        dst[slot]=std::max(dst[slot],src[i]);
    }
    *loud=std::max(.0001,*std::max_element(dst,dst+count));
    return 0;
}
int control_wavebars(const double* src, I n, double* dst, I count, double* loud) noexcept {
    if (count<=0) return 1;
    double level=.0001;
    I start=0;
    for (I bar=0;bar<count;++bar) {
        I stop=((bar+1)*n+count-1)/count;
        double peak=0;
        for (I i=start;i<stop;++i) peak=std::max(peak,src[i]);
        dst[bar]=peak;
        level=std::max(level,peak);
        start=stop;
    }
    *loud=level;
    return 0;
}

// All three algorithms receive the same prebuilt timing array. URL identity
// is represented by its index. -1 denotes a missing RTT or no current server.
static I decide(const double* ms, I current, I best) {
    if (best<0) return current;
    if (current>=0 && ms[current]>=0) {
        double now=ms[current];
        if (!(now-ms[best]>=40 && ms[best]<=now*.7)) return current;
    }
    return best;
}
int original_choose(const double* ms, I n, I current, I* result) noexcept {
    std::vector<std::pair<double,I>> alive;
    alive.reserve(n);
    for (I i=0;i<n;++i) if (ms[i]>=0) alive.emplace_back(ms[i],i);
    std::sort(alive.begin(),alive.end());
    *result=decide(ms,current,alive.empty() ? -1 : alive.front().second);
    return 0;
}
int control_choose(const double* ms, I n, I current, I* result) noexcept {
    I best=-1;
    for (I i=0;i<n;++i) if (ms[i]>=0 && (best<0 || ms[i]<ms[best])) best=i;
    *result=decide(ms,current,best);
    return 0;
}
int original_network_tier(double rtt, double kbps, I* result) noexcept {
    if ((kbps>=0 && kbps<200) || rtt>900) *result=0;
    else if ((kbps>=0 && kbps<2000) || rtt>350) *result=1;
    else *result=2;
    return 0;
}
