package com.linea.messenger.spektr;

/** Stateless bridge. No Android classes, no managed handles retained and no UI or network callbacks. */
public final class SpektrNative {
    private SpektrNative() {}
    private static volatile boolean ready = load();
    public static boolean available() { return ready; }
    private static boolean load() {
        try {
            System.loadLibrary("invizent_spektr");
            return true;
        } catch (LinkageError | SecurityException unavailable) {
            return false;
        }
    }

    private static native boolean upscale0(int[] input, int[] output, int width, int height, int scale);
    private static native boolean luma0(int[] input, byte[] output);
    private static native double bars0(double[] input, double[] output);
    private static native int choose0(double[] times, int current);

    /** When false, Kotlin must write the whole output, including any previously completed strips. */
    public static boolean upscale(int[] input, int[] output, int width, int height, int scale) {
        if (ready) try { return upscale0(input, output, width, height, scale); }
        catch (LinkageError unavailable) { ready = false; }
        return false;
    }

    public static boolean luma(int[] input, byte[] output) {
        if (ready) try { return luma0(input, output); }
        catch (LinkageError unavailable) { ready = false; }
        return false;
    }

    public static double bars(double[] input, double[] output) {
        if (ready) try { return bars0(input, output); }
        catch (LinkageError unavailable) { ready = false; }
        return -1;
    }

    public static int choose(double[] times, int current) {
        if (ready) try { return choose0(times, current); }
        catch (LinkageError unavailable) { ready = false; }
        return -2;
    }
}
