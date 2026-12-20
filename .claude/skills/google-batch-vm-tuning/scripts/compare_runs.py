#!/usr/bin/env python3
"""Compare two runs per process from job_timeline.py output, sorted by the change in total task time.

usage: compare_runs.py BASE.tsv NEW.tsv [--labels base new] [--group 'LABEL=PROC1+PROC2' ...] [--min-hours 0]
Per process: tasks, machine (base -> new), total task hours (sum of trace `duration`, what Batch bills), the change, and a split of the
change in the MEDIAN task into tool time (realtime), wait for a VM (queue = created -> SCHEDULED, plus provision = SCHEDULED -> RUNNING)
and the rest (Fusion upload / agent overhead = duration - realtime - queue - provision).  Positive = NEW slower.
--group merges processes under one label on both sides (e.g. 'SORT+MERGE=PICARD_SORTSAM+GATK4_MERGEBAMALIGNMENT' vs a replacement module).
A process that exists in only one run is shown with the other side empty.
"""
import argparse, csv, statistics as st, collections

ap = argparse.ArgumentParser(); ap.add_argument('base'); ap.add_argument('new')
ap.add_argument('--labels', nargs=2, default=['base', 'new']); ap.add_argument('--group', action='append', default=[])
ap.add_argument('--min-hours', type=float, default=0.0)
a = ap.parse_args()
alias = {p: g.split('=')[0] for g in a.group for p in g.split('=')[1].split('+')}
alias.update({g.split('=')[0]: g.split('=')[0] for g in a.group})  # a label may also name the replacement module

def load(f):
    d = collections.defaultdict(list)
    for r in csv.DictReader(open(f), delimiter='\t'):
        r['process'] = alias.get(r['process'], r['process'])
        for k in ('duration', 'realtime', 'queue', 'provision'): r[k] = float(r[k]) if r[k] != '' else None
        d[r['process']].append(r)
    return d

def med(rows, k):
    v = [r[k] for r in rows if r[k] is not None]; return st.median(v) if v else None

def stats(rows):
    if not rows: return None
    wait = [(r['queue'] or 0) + (r['provision'] or 0) for r in rows]
    return dict(n=len(rows), hrs=sum(r['duration'] for r in rows) / 3600, dur=med(rows, 'duration'), rt=med(rows, 'realtime'),
                q=st.median([r['queue'] or 0 for r in rows]), qmax=max(r['queue'] or 0 for r in rows),
                w=st.median(wait), mach='/'.join(sorted({r['machine'] for r in rows if r['machine']})) or '?')

B, N = load(a.base), load(a.new); out = []
for p in set(B) | set(N):
    b, n = stats(B.get(p)), stats(N.get(p)); out.append((p, b, n, (n['hrs'] if n else 0) - (b['hrs'] if b else 0)))
out.sort(key=lambda x: -x[3])
f = lambda x, w=7: f"{x/60:{w}.1f}" if x is not None else ' ' * w
print(f"{'process':38} {'n':>7} {'machine ' + a.labels[0]:>22} {'machine ' + a.labels[1]:>22} {'hrs ' + a.labels[0]:>9} {'hrs ' + a.labels[1]:>9} {'d hrs':>7}"
      f" | median task, minutes: {'d total':>7} {'d tool':>7} {'d wait':>7} {'d other':>7} {'max q':>6}")
for p, b, n, d in out:
    if abs(d) < a.min_hours and (b is None or n is None): continue
    nn = f"{b['n'] if b else 0}/{n['n'] if n else 0}"
    row = f"{p[:38]:38} {nn:>7} {(b or {}).get('mach',''):>22} {(n or {}).get('mach',''):>22} {(b or {}).get('hrs',0):9.2f} {(n or {}).get('hrs',0):9.2f} {d:7.2f} | "
    if b and n:
        dt, dr, dw = n['dur'] - b['dur'], n['rt'] - b['rt'], n['w'] - b['w']
        row += f"{'':23}{f(dt)} {f(dr)} {f(dw)} {f(dt - dr - dw)} {n['qmax']/60:6.1f}"
    print(row)
tb = sum(x[1]['hrs'] for x in out if x[1]); tn = sum(x[2]['hrs'] for x in out if x[2])
print(f"{'TOTAL task hours':38} {'':>7} {'':>22} {'':>22} {tb:9.2f} {tn:9.2f} {tn - tb:7.2f}")
