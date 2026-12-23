#include "Reference.h"
#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <stdexcept>
#include <string>
#include <vector>

using I=int64_t;
using U=uint32_t;
using B=uint8_t;
using F=double;
using Vec=std::vector<F>;
template<class T> using Buf=std::vector<T>;

static void check(bool test,const char* why) { if (!test) throw std::runtime_error(why); }
struct Prng {
    U state=0x517cc1b7;
    U next() { return state=state*1664525u+1013904223u; }
};
static Buf<U> pixels(I n) {
    Prng r;
    Buf<U> p(n);
    for(auto& x:p) x=r.next();
    if (n>=3) { p[0]=0; p[1]=0xffffffffu; p[2]=0xff000000u; }
    return p;
}
static Vec levels(I n) {
    Prng r;
    Vec a(n);
    for (auto& x:a) x=(r.next()>>8)/16777215.;
    return a;
}
struct Routes {
    static constexpr int rows=256;
    I width;
    Vec ms;
    std::array<I,rows> active{};
    explicit Routes(I w):width(w),ms(w*rows) {
        Prng r;
        for (I i=0;i<rows;++i) {
            active[i]=(r.next()>>8)%(w+1)-1;
            for (I j=0;j<w;++j) {
                U x=r.next()>>8;
                ms[i*w+j]=i%16==0 || x%6==0 ? -1 : F(x%1201);
            }
        }
    }
};
static constexpr auto photo=std::array{original_upscale,control_upscale,spektr_upscale};
static constexpr auto wave=std::array{original_wavebars,control_wavebars,spektr_wavebars};
extern "C" decltype(spektr_luma) spektr_old_luma;
static constexpr auto luma=std::array{original_luma,control_luma,spektr_luma,spektr_old_luma};
static constexpr auto choose=std::array{original_choose,control_choose,spektr_choose};
static constexpr auto tier=std::array{original_network_tier,original_network_tier,spektr_network_tier};

// Full outputs compared in a separate process, never inside timing or RSS runs.
static void verify() {
    I pixelsChecked=0,barsChecked=0,lumaChecked=0,choices=0,tiers=0;
    for (auto shape:std::array<std::array<I,3>,10>{{
        {1,1,2},{1,1,4},{1,13,4},{3,1,2},{127,9,2},{128,3,4},
        {129,21,2},{257,17,4},{640,480,2},{320,240,4}}}) {
        auto [w,h,s]=shape;
        auto src=pixels(w*h);
        I n=w*h*s*s;
        Buf<U> ref(n),out(n);
        for (auto f:photo) {
            I written=-1;
            auto& dst=f==photo[0]?ref:out;
            std::fill(dst.begin(),dst.end(),f==photo[0] ? 0U : 0xabad1deaU);
            check(f(src.data(),w*h,dst.data(),n,w,h,s,&written)==0 && written==n,"upscale status");
            check(dst==ref,"upscale mismatch");
        }
        pixelsChecked+=n;
    }
    for (I n:{0,1,7,103,104,105,600,20000}) for (I count:{1,7,104}) {
        auto src=levels(n);
        if(n==1) src[0]=0.;
        Vec ref(count), out(count);
        F expected=-1.;
        for(auto f:wave) {
            F loud=-1;
            auto& dst=f==wave[0]?ref:out;
            std::fill(dst.begin(),dst.end(),-1.);
            check(f(src.data(),n,dst.data(),count,&loud)==0,"wave status");
            if(f==wave[0]) expected=loud;
            check(dst==ref && loud==expected,"wave mismatch");
        }
        barsChecked+=count;
    }
    for(I n:{3,17,1600*1200}) {
        auto src=pixels(n);
        Buf<B> ref(n),out(n);
        for(auto f:luma) {
            I written=-1;
            auto& dst=f==luma[0]?ref:out;
            std::fill(dst.begin(),dst.end(),f==luma[0]?0:123);
            check(f(src.data(),n,dst.data(),n,&written)==0 && written==n,"luma status");
            check(dst==ref && dst[0]==255 && dst[1]==255 && dst[2]==0,"luma mismatch");
        }
        lumaChecked+=n;
    }
    auto verifyRoute=[&](const F* ms,I n,I current) {
        I expected=-2;
        for(auto f:choose) {
            I result=-3;
            check(f(ms,n,current,&result)==0,"choose status");
            if(f==choose[0]) expected=result;
            check(result==expected,"choose mismatch");
        }
        ++choices;
    };
    for (I n:{1,2,3,32}) {
        Routes data(n);
        for (I i=0;i<Routes::rows;++i) verifyRoute(&data.ms[i*n],n,data.active[i]);
    }
    for (auto ms:{Vec{},Vec{-1,-1},Vec{100,61},Vec{100,60},Vec{200,140},Vec{200,141},Vec{20,20,20}})
        for (I i=-1;i<I(ms.size());++i) verifyRoute(ms.data(),ms.size(),i);
    for (F r:{-1,0,350,351,900,901}) for (F k:{-1,0,199,200,1999,2000}) {
        I a=-1,b=-1;
        check(tier[0](r,k,&a)==0 && tier[2](r,k,&b)==0 && a==b,"tier boundary");
        ++tiers;
    }
    std::fprintf(stderr,"Exact parity: %lld upscale pixels, %lld bars (+loudest), %lld luma values, %lld choices, %lld tier cases.\n",
                 (long long)pixelsChecked,(long long)barsChecked,(long long)lumaChecked,(long long)choices,(long long)tiers);
}

// Hashes are computed once after timing and checked across processes.
// Every invocation crosses translation units with LTO disabled; the compiler
// barrier also makes consecutive stores visible even for identical inputs.
static uint64_t digest=14695981039346656037ULL;
template<class T> static void consume(const T* p,size_t count) {
    const auto* b=reinterpret_cast<const unsigned char*>(p);
    for(size_t i=0;i<count*sizeof(T);++i) digest=(digest^b[i])*1099511628211ULL;
}
struct Time { I reps; I ns; };
template<class Op> static Time measure(I reps, Op call) {
    auto loop=[&](I n) {
        for(I i=0;i<n;++i) {
            call(i);
            __asm__ __volatile__("":::"memory");
        }
    };
    loop(std::max(I(1),reps/8));
    auto start=std::chrono::steady_clock::now();
    loop(reps);
    auto end=std::chrono::steady_clock::now();
    return {reps,std::chrono::duration_cast<std::chrono::nanoseconds>(end-start).count()};
}
static Time bench(const std::string& task,int method) {
    if(task=="upscale2" || task=="upscale4") {
        I s=task=="upscale2"?2:4, w=1280/s,h=960/s,m=w*h*s*s;
        auto src=pixels(w*h);
        Buf<U> dst(m);
        auto f=photo.at(method);
        auto t=measure(1,[&](I){
            I written=-1;
            check(f(src.data(),w*h,dst.data(),m,w,h,s,&written)==0 && written==m,"upscale status");
        });
        consume(dst.data(),dst.size());
        return t;
    }
    if(task=="luma") {
        I n=1600*1200;
        auto src=pixels(n);
        Buf<B> dst(n);
        auto f=luma.at(method);
        auto t=measure(2,[&](I){
            I written=-1;
            check(f(src.data(),n,dst.data(),n,&written)==0 && written==n,"luma status");
        });
        consume(dst.data(),dst.size());
        return t;
    }
    if(task=="wave600" || task=="wave20000") {
        I n=task=="wave600"?600:20000;
        auto src=levels(n);
        Vec dst(104);
        auto f=wave.at(method);
        F loud=-1.;
        auto t=measure(n==600?8192:256,[&](I){
            check(f(src.data(),n,dst.data(),104,&loud)==0,"wave status");
        });
        consume(dst.data(),dst.size());
        consume(&loud,1);
        return t;
    }
    if(task=="choose2" || task=="choose32") {
        I n=task=="choose2"?2:32;
        Routes data(n);
        auto f=choose.at(method);
        std::array<I,Routes::rows> dst{};
        auto t=measure(n==2?1048576:65536,[&](I i) {
            I j=i%Routes::rows;
            check(f(&data.ms[j*n],n,data.active[j],&dst[j])==0,"choose status");
        });
        consume(dst.data(),dst.size());
        return t;
    }
    if(task=="tier") {
        check(method!=1,"no separate optimized tier control");
        auto f=tier.at(method);
        Routes data(2);
        std::array<I,Routes::rows> dst{};
        auto t=measure(2097152,[&](I i) {
            I j=i%Routes::rows;
            check(f(data.ms[j*2],data.ms[j*2+1]<0 ? -1 : data.ms[j*2+1]*2,&dst[j])==0,"tier status");
        });
        consume(dst.data(),dst.size());
        return t;
    }
    throw std::runtime_error("unknown workload");
}
static I peakKiB() {
    std::ifstream status("/proc/self/status");
    std::string field,line,unit;
    I peak=0;
    while(status>>field) {
        if(field=="VmHWM:") {
            status>>peak>>unit;
            check(peak>0 && unit=="kB","invalid VmHWM");
            return peak;
        }
        std::getline(status,line);
    }
    throw std::runtime_error("Linux /proc/self/status VmHWM required");
}
int main(int argc, char** argv) try {
    if(argc==1) {verify();return 0;}
    check(argc==4,"usage: bench task method round");
    int method=std::stoi(argv[2]);
    auto t=bench(argv[1],method);
    static const char* names[]={"original","control","spektr","spektr_old"};
    std::printf("%s,%s,%s,%lld,%lld,%lld,%016llx\n",argv[1],names[method],argv[3],
                (long long)t.reps,(long long)t.ns,(long long)peakKiB(),(unsigned long long)digest);
} catch(const std::exception& e) {
    std::fprintf(stderr,"FAIL: %s\n",e.what());
    return 1;
}
