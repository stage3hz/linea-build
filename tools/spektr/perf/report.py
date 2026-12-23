"""Aggregate separate native processes. No workers launched by this script."""
import csv
import statistics
import sys
from pathlib import Path

tasks = ['upscale2','upscale4','luma','wave600','wave20000','choose2','choose32','tier']
variants = ['original','control','spektr','spektr_old']
groups = {}
checksums = {}
with Path(sys.argv[1]).open(newline='') as stream:
    for row in csv.DictReader(stream):
        task, variant = row['task'], row['variant']
        elapsed, calls, peak = map(int,(row['elapsed_ns'],row['calls'],row['peak_kib']))
        sample = int(row['round'])
        if min(elapsed,calls,peak) <= 0 or sample not in range(12):
            raise ValueError(f'Bad sample: {row}')
        data = (calls,row['digest'])
        if data != checksums.setdefault(task,data):
            raise ValueError(f'Work differs: {row}')
        group = groups.setdefault((task,variant),{})
        if sample in group:
            raise ValueError(f'Duplicate sample: {row}')
        group[sample] = elapsed/calls,peak

out = csv.writer(sys.stdout,lineterminator='\n')
out.writerow(['task','variant','n','median_ns','q1_ns','q3_ns','median_peak_kib','max_peak_kib','original_over_median'])
for task in tasks:
    for variant in variants:
        if (variant=='spektr_old' and task!='luma') or (variant=='control' and task=='tier'):
            continue
        data = groups.pop((task,variant))
        if len(data)!=12: raise ValueError(f'Incomplete series: {task} {variant}')
        times,peaks=zip(*data.values())
        q1,med,q3=statistics.quantiles(times,n=4,method='inclusive')
        if variant=='original': baseline=med
        out.writerow([task,variant,len(times),f'{med:.3f}',f'{q1:.3f}',f'{q3:.3f}',
                      statistics.median(peaks),max(peaks),f'{baseline/med:.3f}'])
if groups: raise ValueError('Unexpected groups: '+str(groups.keys()))
