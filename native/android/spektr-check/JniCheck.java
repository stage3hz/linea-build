import com.linea.messenger.spektr.SpektrNative;
import java.util.Arrays;
import java.util.Random;

/** Linux JVM reference, not a Kotlin or Android timing. Run with -ea and -Xcheck:jni. */
public final class JniCheck {
    static double cubic(double t) {
        t = Math.abs(t);
        if (t <= 1.0) return (1.5*t - 2.5)*t*t + 1.0;
        return t < 2.0 ? ((-.5*t + 2.5)*t - 4.0)*t + 2.0 : 0.0;
    }
    static int channel(double d) { return (int)Math.max(0, Math.min(255, Math.round(d))); }
    static int pixel(int[] src, int w, int h, double x, double y) {
        int ix = (int)Math.floor(x), iy = (int)Math.floor(y);
        double a=0, r=0, g=0, b=0;
        for (int dy=-1; dy<=2; dy++) for (int dx=-1; dx<=2; dx++) {
            double weight = cubic(x-(ix+dx))*cubic(y-(iy+dy));
            int z = src[Math.max(0,Math.min(h-1,iy+dy))*w + Math.max(0,Math.min(w-1,ix+dx))];
            double alpha = z>>>24;
            a += alpha*weight;
            r += ((z>>>16)&255)*alpha*weight;
            g += ((z>>>8)&255)*alpha*weight;
            b += (z&255)*alpha*weight;
        }
        if (a<=.5) return 0;
        return (channel(a)<<24) | (channel(r/a)<<16) | (channel(g/a)<<8) | channel(b/a);
    }
    static int blend(int v, int a) { return (v*a + 255*(255-a) + 127) / 255; }

    public static void main(String[] args) {
        if (!JniCheck.class.desiredAssertionStatus()) throw new IllegalStateException("Use -ea");
        if (args.length > 0) {
            assert !SpektrNative.available();
            assert !SpektrNative.upscale(new int[]{3}, new int[4], 1, 1, 2);
            assert SpektrNative.choose(new double[]{21}, -1) == -2;
            System.out.println("Missing JNI fallback OK");
            return;
        }
        assert SpektrNative.available();
        Random rand = new Random(846);
        int total = 0, luma = 0;
        int[][] shapes = {{1,1},{5,2},{127,55},{128,91},{129,275},{640,480},{320,240},{701,100}};
        for (int[] wh : shapes) {
            int w = wh[0], h = wh[1];
            int[] src = new int[w*h];
            for (int i=0; i<src.length; i++) src[i] = rand.nextInt();
            for (int scale : new int[]{2,4}) {
                int[] dst = new int[w*h*scale*scale];
                assert SpektrNative.upscale(src, dst, w, h, scale);
                for (int y=0; y<h*scale; y++) for (int x=0; x<w*scale; x++) {
                    int target = pixel(src, w, h, (x+.5)/scale-.5, (y+.5)/scale-.5);
                    assert dst[y*w*scale+x] == target : w+","+h+","+x+","+y;
                }
                total += dst.length;
            }
            byte[] output = new byte[src.length];
            assert SpektrNative.luma(src, output);
            for (int i=0; i<src.length; i++) {
                int p=src[i], a=p>>>24;
                int value=(77*blend(p>>>16&255,a) + 150*blend(p>>>8&255,a) + 29*blend(p&255,a) + 128)/256;
                assert (output[i]&255) == value;
            }
            luma += output.length;
        }
        System.out.println("Linux JVM JNI, compared with Java pixel formula: "+total+", luma: "+luma);
        int cases = 0;
        for (int n : new int[]{1,5,104,600,1024,6000,20000,65536}) for (int count : new int[]{1,2,63,104,156,1024}) {
            double[] samples = new double[n], before = new double[count], output = new double[count];
            double peak=.0001;
            for (int i=0; i<n; i++) {
                samples[i]=rand.nextDouble();
                int idx=i*count/n;
                before[idx]=Math.max(before[idx],samples[i]);
                peak=Math.max(peak,samples[i]);
            }
            assert SpektrNative.bars(samples,output)==peak;
            assert Arrays.equals(before,output);
            cases++;
        }
        System.out.println("Wave cases "+cases);
        assert SpektrNative.bars(new double[]{Double.NaN}, new double[1])<0;
        int[] levels={-1,0,40,60,61,100,139,140,141,200};
        cases = 0;
        for (int a:levels) for (int b:levels) for (int c:levels) for (int cur=-1; cur<3; cur++) {
            double[] delays = {a,b,c};
            int best = -1;
            for (int j=0; j<3; j++) if (delays[j]>=0 && (best<0 || delays[j]<delays[best])) best=j;
            int chosen = best;
            if (best==-1 || (cur!=-1 && delays[cur]>=0 &&
                  !(delays[cur]-delays[best]>=40 && delays[best]<=delays[cur]*.7))) chosen=cur;
            assert SpektrNative.choose(delays,cur) == chosen;
            cases++;
        }
        System.out.println("Rank cases "+cases);
        assert !SpektrNative.upscale(new int[]{1},new int[3],1,1,2);
        assert !SpektrNative.luma(new int[4],new byte[3]);
        assert SpektrNative.choose(new double[]{Double.NaN},0)==-2;
        System.out.println("JNI smoke tests passed");
    }
}
