#!/usr/bin/env python3
"""The primary output of a tuning session: ONE markdown table of every step whose machine changed between two runs, then a list of steps still over-provisioned.

usage: summary_table.py --base-tsv BASE_tasks.tsv --base-trace T [T ...] --new-tsv NEW_tasks.tsv --new-trace T [T ...]
                        [--labels run1 run2] [--group 'LABEL=PROC1+PROC2' ...] [--min-cost 0.5]
The *_tasks.tsv files come from job_timeline.py (machine, duration, realtime, in seconds); the traces give %cpu and peak_rss (joined by task name).
Pass every execution_trace of a resumed run. FAILED / ABORTED rows are ignored (list retries separately).
A --group row mixes the tasks of its member steps (e.g. sort + merge), so read its medians loosely and use compare_runs.py --group for its hours.

Table 1, one row per step whose machine differs (or that exists on one side only, e.g. a replaced module; use --group to pair those):
  n, machine base -> new, median tool time (realtime, min) base -> new, speedup, whole-machine $ per task base -> new (and % change),
  cores used (median %cpu / 100) out of the new vCPUs, peak GiB (max peak_rss) out of the new VM's GiB, step $ in the new run (sum over tasks of
  machine price x duration), and a rule-based hint (the human decides: critical-path steps and user decisions override it).
Table 2, steps of the NEW run with step cost >= --min-cost that use < 60% of cores or < 50% of memory ("still over-provisioned"), by cost.
Prices (us-central1 on-demand; see references/pipeline-tuning.md; re-check before relying on them): n2 core $0.03161/h, RAM $0.00424/GiB-h,
100 GB pd-balanced $0.10/GiB-month, external IP $0.005/h. Tool-time $ understates the bill by the start/upload gap; the % change is what matters.
"""
import argparse, csv, re, statistics as st, collections

ap = argparse.ArgumentParser()
ap.add_argument('--base-tsv', required=True); ap.add_argument('--base-trace', nargs='+', required=True)
ap.add_argument('--new-tsv', required=True); ap.add_argument('--new-trace', nargs='+', required=True)
ap.add_argument('--labels', nargs=2, default=['base', 'new']); ap.add_argument('--group', action='append', default=[])
ap.add_argument('--min-cost', type=float, default=0.5)
ap.add_argument('--dag', help='pipeline_info/pipeline_dag_*.html of the NEW run (adds the critical-path column)')
a = ap.parse_args()
alias = {p: g.split('=')[0] for g in a.group for p in g.split('=')[1].split('+')}
FAMILY = {'standard': 4, 'highmem': 8, 'highcpu': 1}

def shape(m):
    x = re.match(r'n2-(standard|highmem|highcpu)-(\d+)$', m or '')
    return (int(x[2]), int(x[2]) * FAMILY[x[1]]) if x else None

def price(m):  # $/h whole machine + 100 GB pd-balanced + external IP
    s = shape(m)
    return s[0] * 0.03161 + s[1] * 0.00424 + 0.10 * 100 / 730 + 0.005 if s else None

def gib(s):
    if s in ('-', ''): return None
    v, u = s.split(); return float(v) * {'KB': 1 / 1024 ** 2, 'MB': 1 / 1024, 'GB': 1, 'TB': 1024}[u]

def load(tsv, traces):
    tr = {}
    for f in traces:
        for r in csv.DictReader(open(f), delimiter='\t'):
            if r['%cpu'] not in ('-', ''): tr[r['name']] = (float(r['%cpu'].rstrip('%')) / 100, gib(r['peak_rss']))
    d = collections.defaultdict(list)
    for r in csv.DictReader(open(tsv), delimiter='\t'):
        if r['status'] not in ('COMPLETED', 'CACHED') or r['duration'] == '' or r['realtime'] == '': continue
        p = alias.get(r['process'], r['process'])
        c = tr.get(r['name'], (None, None))
        d[p].append(dict(m=r['machine'], dur=float(r['duration']) / 60, rt=float(r['realtime']) / 60, cpu=c[0], rss=c[1]))
    return d

def med(v):
    v = [x for x in v if x is not None]; return st.median(v) if v else None

def summ(rows):
    if not rows: return None
    m = collections.Counter(r['m'] for r in rows).most_common(1)[0][0]
    pt = [price(r['m']) * r['rt'] / 60 for r in rows if price(r['m'])]
    return dict(n=len(rows), m=m, rt=med(r['rt'] for r in rows), tc=med(pt),
                cost=sum(price(r['m']) * r['dur'] / 60 for r in rows if price(r['m'])),
                cpu=med(r['cpu'] for r in rows), rss=max([r['rss'] or 0 for r in rows]), hrs=sum(r['dur'] for r in rows) / 60)

def critical_path(dag_file, tsv):
    """Slack (minutes) per process from the Nextflow DAG (mermaid, pipeline_info/pipeline_dag_*.html of the NEW run) and the longest task of each
    process: the longest path through the DAG is the critical path; slack = how much a process could slow before it lengthens the run.
    A process called twice counts once per call; edges that would form a cycle (reused channels) are dropped.  Approximate: assumes shards run in
    parallel, so a step's weight is its slowest task, and ignores queueing."""
    import sys, functools
    sys.setrecursionlimit(100000)
    dag = open(dag_file).read()
    names = {m[1]: m[2] for m in re.finditer(r'^\s*(v\d+)\(\["([^"]+)"\]\)', dag, re.M)}
    succ = collections.defaultdict(set)
    for m in re.finditer(r'^\s*(v\d+)\s*-->\s*(?:\|[^|]*\|\s*)?(v\d+)', dag, re.M): succ[m[1]].add(m[2])
    color, back = {}, []
    def dfs(n):
        color[n] = 1
        for m in sorted(succ[n]):
            if color.get(m) == 1: back.append((n, m))
            elif m not in color: dfs(m)
        color[n] = 2
    for n in sorted(succ):
        if n not in color: dfs(n)
    for x, y in back: succ[x].discard(y)
    def psucc(p):  # next processes, passing through operator nodes
        out, seen, stack = set(), set(), list(succ[p])
        while stack:
            n = stack.pop()
            if n in seen: continue
            seen.add(n)
            if n in names: out.add(n)
            else: stack.extend(succ[n])
        return out
    ps = {p: psucc(p) for p in names}
    preds = collections.defaultdict(set)
    for p in names:
        for q in ps[p]: preds[q].add(p)
    dur = collections.defaultdict(list)
    for r in csv.DictReader(open(tsv), delimiter='\t'):
        if r['status'] in ('COMPLETED', 'CACHED') and r['duration'] != '': dur[r['process']].append(float(r['duration']) / 60)
    w = {p: max(dur.get(names[p], [0.0])) for p in names}
    @functools.lru_cache(None)
    def down(p): return w[p] + max([down(q) for q in ps[p] if q != p] or [0.0])
    @functools.lru_cache(None)
    def up(p): return w[p] + max([up(q) for q in preds[p] if q != p] or [0.0])
    total = max(down(p) for p in names)
    slack = {}
    for p in names:
        s = total - (up(p) + down(p) - w[p])
        slack[names[p]] = min(s, slack.get(names[p], s))
    chain, cur = [], max((p for p in names if not preds[p]), key=down)
    while True:
        chain.append(f"{names[cur]} ({w[cur]:.0f})")
        nxt = [q for q in ps[cur] if q != cur]
        if not nxt: break
        cur = max(nxt, key=down)
    return slack, total, chain

SLACK, CHAIN = {}, None
if a.dag:
    SLACK, _total, CHAIN = critical_path(a.dag, a.new_tsv)
    # a --group label takes the smallest slack of its members
    for g in a.group:
        lab, mem = g.split('=')[0], g.split('=')[1].split('+')
        s = [SLACK[m] for m in mem + [lab] if m in SLACK]
        if s: SLACK[lab] = min(s)

def crit(p):
    if not a.dag or p not in SLACK: return ''
    s = SLACK[p]
    return 'CRITICAL' if s <= 1 else (f'near ({s:.0f} min slack)' if s <= 15 else f'no ({s:.0f} min slack)')

B, N = load(a.base_tsv, a.base_trace), load(a.new_tsv, a.new_trace)
rows = []
for p in set(B) | set(N):
    b, n = summ(B.get(p)), summ(N.get(p))
    if n is None: rows.append((p, b, n)); continue
    if b is None or b['m'] != n['m']: rows.append((p, b, n))
rows.sort(key=lambda x: -((x[2] or x[1])['cost']))

def f(v, fmt='{:.0f}'): return fmt.format(v) if v is not None else ''
print(f"| Step | n | Machine {a.labels[0]} -> {a.labels[1]} | Tool min | Speedup | $/task | Cores used | Peak GiB | Step $ {a.labels[1]} | Critical path | Hint |")
print('|---|---|---|---|---|---|---|---|---|---|---|')
for p, b, n in rows:
    if n is None:
        print(f"| {p} | {b['n']} | {b['m'][3:]} -> (gone) | {f(b['rt'])} -> | | | | | | | removed; see its replacement |"); continue
    s = shape(n['m']); cores = f"{n['cpu']:.1f}/{s[0]}" if n['cpu'] is not None and s else ''
    mem = f"{n['rss']:.1f}/{s[1]}" if s else ''
    if b is None:
        print(f"| {p} | {n['n']} | (new) -> {n['m'][3:]} | -> {f(n['rt'])} | | | {cores} | {mem} | {n['cost']:.2f} | {crit(p)} | new step |"); continue
    sp = b['rt'] / n['rt'] if n['rt'] else None
    dc = (n['tc'] / b['tc'] - 1) * 100 if b['tc'] and n['tc'] else None
    hint = '' if dc is None else ('keep (cheaper)' if dc <= 0 else ('costs more: revert unless critical path / needed' if dc > 5 else 'about equal'))
    print(f"| {p} | {n['n']} | {b['m'][3:]} -> {n['m'][3:]} | {f(b['rt'])} -> {f(n['rt'])} | {f(sp, '{:.2f}x')} | "
          f"{f(b['tc'], '{:.3f}')} -> {f(n['tc'], '{:.3f}')} ({f(dc, '{:+.0f}')}%) | {cores} | {mem} | {n['cost']:.2f} | {crit(p)} | {hint} |")

print(f"\nStill over-provisioned in {a.labels[1]} (step $ >= {a.min_cost}; cores used < 60% of vCPUs or peak memory < 50% of the VM):\n")
print('| Step | n | Machine | Cores used | Peak GiB | Step $ |\n|---|---|---|---|---|---|')
for p in sorted(N, key=lambda p: -(summ(N[p]) or {'cost': 0})['cost']):
    n = summ(N[p]); s = shape(n['m'])
    if not s or n['cost'] < a.min_cost or n['cpu'] is None: continue
    if n['cpu'] / s[0] < 0.6 or n['rss'] / s[1] < 0.5:
        print(f"| {p} | {n['n']} | {n['m'][3:]} | {n['cpu']:.1f}/{s[0]} | {n['rss']:.1f}/{s[1]} | {n['cost']:.2f} |")
if CHAIN: print("\nCritical path (task minutes of the slowest shard): " + ' -> '.join(CHAIN) + ".  CRITICAL = on the longest path, so a slower step lengthens the run; near/no = slack in minutes.  Approximate (see critical_path docstring).")
print("\nCores used is the AVERAGE over the task: a step with short multithreaded bursts reads low but still gains from more cores; check the Fusion "
      "metrics time series (.fusion/metrics.jsonl.gz in the work dir) before shrinking a critical-path step.")
