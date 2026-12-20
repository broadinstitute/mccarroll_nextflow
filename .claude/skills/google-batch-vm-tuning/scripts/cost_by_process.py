#!/usr/bin/env python3
"""Whole-pipeline cost per process from a Nextflow trace plus a machines file (see references/pipeline-tuning.md, "Re-running the analysis").

usage: cost_by_process.py TRACE.txt MACHINES.txt
MACHINES.txt: one line per process: `PROCESS machineType cpuMilli memoryMib` (made with `gcloud batch jobs describe`, one job per process).
Cost = whole machine x duration (vCPU + RAM + 100 GB balanced PD, +T4 for CELLBENDER*), us-central1 on-demand; verify prices before relying.
`idle` = what the machine-type rounding wastes (machine capacity minus the request), the cost of an ill-fitting request.
`cpu` = median average CPU use as a fraction of the VM's vCPUs; `rss` = peak RSS as a fraction of the VM's RAM (both against the whole machine, which is what is billed;
Nextflow's own efficiency columns compare with the request, which does not cap anything).  Java tools fill their heap, so a high `rss` can just mean the heap was big.
Rank by `%` (share of run cost) first: steps under about 1% each are not worth tuning.
"""
import csv, re, sys, collections

CPU, GB, T4, DISK = 0.031611, 0.004237, 0.35, 100 * 0.10 / 730   # $/vCPU-h, $/GiB-h, $/h, $/h of a 100 GB balanced PD

def shape(mt):
    fam, kind, n = mt.split('-'); n = int(n)
    return n, {'standard': 4 if fam == 'n2' else 3.75, 'highmem': 8 if fam == 'n2' else 6.5, 'highcpu': 1 if fam == 'n2' else 0.9}[kind] * n

def dur(s):
    return sum(float(v) * {'ms': .001, 's': 1, 'm': 60, 'h': 3600, 'd': 86400}[u] for v, u in re.findall(r'([\d.]+)(ms|s|m|h|d)', s))

def mem(s):
    if s in ('-', ''): return 0
    v, u = s.split(); return float(v) * {'B': 1e-9, 'KB': 1e-6, 'MB': 1e-3, 'GB': 1}[u]

M = {l.split()[0]: (l.split()[1], int(l.split()[2]) / 1000, int(l.split()[3]) / 1024) for l in open(sys.argv[2]) if len(l.split()) == 4}
A = collections.defaultdict(lambda: dict(n=0, h=0, cost=0, idle=0, cpu=[], rss=0))
for r in csv.DictReader(open(sys.argv[1]), delimiter='\t'):
    p = r['name'].split(' (')[0].split(':')[-1]
    if p not in M or r['native_id'] == '-': continue
    mt, c, m = M[p]; n, g = shape(mt); h = dur(r['duration']) / 3600
    a = A[p]; a['n'] += 1; a['h'] += h
    a['cost'] += (n * CPU + g * GB + (T4 if p.startswith('CELLBENDER') else 0) + DISK) * h
    a['idle'] += ((n - c) * CPU + (g - m) * GB) * h
    if r['%cpu'] not in ('-', ''): a['cpu'].append(float(r['%cpu'].rstrip('%')))
    a['rss'] = max(a['rss'], mem(r['peak_rss'])); a['mt'] = mt; a['n_cpu'] = n; a['gb'] = g
tot = sum(a['cost'] for a in A.values())
for p, a in sorted(A.items(), key=lambda x: -x[1]['cost']):
    cp = sorted(a['cpu'])
    print(f"{p[:40]:40s} {a['n']:3d} {a['mt']:15s} {a['h']:6.1f}h ${a['cost']:6.2f} {100*a['cost']/tot:5.1f}% idle${a['idle']:5.2f} cpu {cp[len(cp)//2]/(100*a['n_cpu']) if cp else 0:4.2f} rss {a['rss']/a['gb'] if a['gb'] else 0:4.2f} ({a['rss']:.1f} GB)")
print('TOTAL $', round(tot, 2), ' idle-by-rounding $', round(sum(a['idle'] for a in A.values()), 2))
