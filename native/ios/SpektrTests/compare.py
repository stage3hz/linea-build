"""Pair two independently compiled Swift executables. No runtime network access."""
from pathlib import Path
from statistics import median
import subprocess, sys
root = Path(sys.argv[1])
linux = sys.argv[2:] == ['--linux']
sim = len(sys.argv) > 2 and not linux
tag = 'SPEKTR_LINUX_SWIFT' if linux else 'SPEKTR_IOS'
target = 'sim' if sim else ('linux' if linux else 'mac')
prefix = ['xcrun','simctl','spawn',sys.argv[2]] if sim else []
def run(mode, case):
    return subprocess.check_output(prefix + [str(root/mode),case], timeout=100)
a = run('swift','verify')
b = run('spektr','verify')
if not a or a!=b: raise RuntimeError('Parity mismatch')
print(f'{tag}_PARITY {target} verified_bytes={len(a)}', flush=True)
for case in ('upscale_x2','scan_bw','voice_600','voice_20000','route','quality'):
    label = case.replace('voice_', 'voice_bars_') if linux else case
    samples = {'swift': [], 'spektr': []}
    expected = None
    for i in range(6):
        order = ['swift','spektr'] if i%2==0 else ['spektr','swift']
        for variant in order:
            lines = run(variant,case).decode().splitlines()
            metrics, = (s for s in lines if s.startswith('MEASURE '))
            n,t,cpu,rss,phys,sig = map(int, metrics.split()[1:])
            if expected is None: expected = (sig,n)
            if (sig,n)!=expected or min(n,t,cpu,rss)<=0: raise RuntimeError((variant,case,metrics))
            print(f'{tag}_RAW {target} {label} {i} {variant} {metrics}',flush=True)
            samples[variant].append((t/n,cpu/n,rss,phys))
    for variant,rows in samples.items():
        t,cpu,rss,phys = map(median,zip(*rows))
        print(f'{tag}_COMPARE {target} {label} {variant} processes={len(rows)} wall_ns={t:.2f} thread_ns={cpu:.2f} rss_bytes={int(rss)} footprint_end_bytes={int(phys)}',flush=True)
print(tag+'_COMPARE_OK',target,flush=True)
