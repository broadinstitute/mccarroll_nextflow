#!/usr/bin/env python3
"""The experiment table: ONE ROW PER TEST OF A PROGRAM, with the program name repeated on every row, kept in ~/vm_tuning_data/experiments.tsv.
A test is a program run with one VM + thread setting (a full run counts as one test of every process in it; a replica task is one test of one process).
To compare a program, select its rows: each row has the settings (machine, requested CPUs and memory, threads), the times, the cost and the efficiency.

  experiments.py show [--program REGEX] [--label REGEX] [--all]               markdown table of the matching rows (sorted by program, date)
  experiments.py import-run --label L --date D --tsv RUN_tasks.tsv --trace T [T ...] [--cache JOB_CACHE_DIR] [--threads 'PROG=--flag' ...] [--source TEXT]
        one row per process and machine from job_timeline.py output + the run's trace(s); --cache (the job_cache of job_timeline.py) supplies the REQUESTED
        CPUs and memory; --threads PROG=--flag records the thread setting as '--flag <requested CPUs>' for programs whose module passes CPUs to that flag
        (give it only where that was true in that run); re-importing a label replaces its rows
  experiments.py apply --json decisions.json                  set the decision (outcome) / notes of existing rows: [{program, label, outcome, notes}]
  experiments.py render [--md ~/vm_tuning_results.md]          rewrite the table block of the markdown log (between the EXPERIMENTS markers) from the TSV
  experiments.py add --program P --label L --machine M [--req-cpus N --req-mem-gb G --threads TEXT --notes TEXT --date D]
        (--from-trace TRACE --match TEXT | --tool-min X --total-min Y --cores C --peak-gib P [--n N]) [--step-n N_PRODUCTION_TASKS]
        one row from a harness trace or by hand; --step-n projects step_cost to the step's real task count (e.g. 12 shards) so replica rows compare with full-run rows

Columns: program, label, date, machine, vcpus, vm_gb (the VM), req_cpus, req_mem_gb (what the task asked for), threads, n (tasks), tool_min (median realtime),
total_min (median duration, what Batch bills), cores_used (median %cpu/100), cpu_eff_pct (cores_used / vcpus), peak_gib (max peak_rss), mem_eff_pct (peak_gib / vm_gb),
outcome (the decision / status for that test), price_per_h (whole VM + 100 GB pd-balanced + external IP), cost_task_tool / cost_task_billed (price x minutes/60), step_cost (sum over the tasks of price x duration), source, notes.
"""
import argparse, csv, collections, json, os, re, statistics as st, sys

DEFAULT = os.path.expanduser('~/vm_tuning_data/experiments.tsv')
COLS = ['program', 'label', 'date', 'machine', 'vcpus', 'vm_gb', 'req_cpus', 'req_mem_gb', 'threads', 'n', 'tool_min', 'total_min', 'cores_used', 'cpu_eff_pct',
        'peak_gib', 'mem_eff_pct', 'price_per_h', 'cost_task_tool', 'cost_task_billed', 'step_cost', 'outcome', 'source', 'notes']
SHOW = ['program', 'label', 'machine', 'req_cpus', 'req_mem_gb', 'threads', 'tool_min', 'total_min', 'step_cost', 'cores_used', 'cpu_eff_pct',
        'peak_gib', 'mem_eff_pct', 'outcome', 'notes']   # n and cost_task_* stay in the file (step_cost = n x cost_task_billed) but are not needed to compare tests of one program
FAMILY = {'standard': 4, 'highmem': 8, 'highcpu': 1}

def shape(m):
    x = re.match(r'n2-(standard|highmem|highcpu)-(\d+)$', m or '')
    return (int(x[2]), int(x[2]) * FAMILY[x[1]]) if x else (None, None)

def price(m):
    c, g = shape(m)
    return c * 0.03161 + g * 0.00424 + 0.10 * 100 / 730 + 0.005 if c else None

def minutes(s):
    if s in ('-', ''): return None
    return sum(float(v) * {'ms': 1 / 60000, 's': 1 / 60, 'm': 1, 'h': 60, 'd': 1440}[u] for v, u in re.findall(r'([\d.]+)(ms|s|m|h|d)', s))

def gib(s):
    if s in ('-', ''): return None
    v, u = s.split(); return float(v) * {'KB': 1 / 1024 ** 2, 'MB': 1 / 1024, 'GB': 1, 'TB': 1024}[u]

def med(v):
    v = [x for x in v if x is not None]; return st.median(v) if v else None

def fmt(v, d=1):
    if v is None or v == '': return ''
    return f'{v:.{d}f}' if isinstance(v, float) else str(v)

def read(path):
    return list(csv.DictReader(open(path), delimiter='\t')) if os.path.exists(path) else []

def write(path, rows):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    rows.sort(key=lambda r: (r['program'], r['date'], r['label'], r['machine']))
    with open(path, 'w', newline='') as f:
        w = csv.DictWriter(f, COLS, delimiter='\t', restval=''); w.writeheader(); w.writerows(rows)

def make_row(program, label, date, source, machine, n, tool, total, cores, peak, step_hours=None, threads='', req_cpus=None, req_mem=None, notes='', outcome=''):
    p = price(machine); c, g = shape(machine)
    step = (p * step_hours) if (p and step_hours is not None) else (p * total * n / 60 if p and total else None)
    return dict(program=program, label=label, date=date, machine=machine, vcpus=fmt(c, 0), vm_gb=fmt(g, 0), req_cpus=fmt(req_cpus, 0), req_mem_gb=fmt(req_mem, 0),
                threads=threads, n=n, tool_min=fmt(tool), total_min=fmt(total), cores_used=fmt(cores),
                cpu_eff_pct=fmt(100 * cores / c if cores and c else None, 0), peak_gib=fmt(peak), mem_eff_pct=fmt(100 * peak / g if peak and g else None, 0),
                price_per_h=fmt(p, 3), cost_task_tool=fmt(p * tool / 60 if p and tool else None, 3), cost_task_billed=fmt(p * total / 60 if p and total else None, 3),
                step_cost=fmt(step, 2), outcome=outcome, source=source, notes=notes)

def upsert(path, new):
    keys = {(r['program'], r['label'], r['machine']) for r in new}
    old = {(r['program'], r['label'], r['machine']): r for r in read(path)}
    for r in new:  # keep a decision already recorded on a row that is re-imported
        o = old.get((r['program'], r['label'], r['machine']))
        if o and not r.get('outcome'): r['outcome'] = o.get('outcome', '')
        if o and not r.get('notes'): r['notes'] = o.get('notes', '')
    write(path, [r for k, r in old.items() if k not in keys] + new)

def cmd_import(a):
    tr, native = {}, {}
    for f in a.trace:
        for r in csv.DictReader(open(f), delimiter='\t'):
            tr[r['name']] = (float(r['%cpu'].rstrip('%')) / 100 if r['%cpu'] not in ('-', '') else None, gib(r['peak_rss']))
            native[r['name']] = r.get('native_id', '')
    flags = dict(t.split('=', 1) for t in a.threads)
    def requested(name):
        if not a.cache or not native.get(name, '-') or native[name] == '-': return None, None
        fn = os.path.join(a.cache, native[name].split('/')[0] + '.json')
        if not os.path.exists(fn): return None, None
        cr = json.load(open(fn))['taskGroups'][0]['taskSpec']['computeResource']
        return int(cr['cpuMilli']) / 1000, int(cr['memoryMib']) / 1024
    g = collections.defaultdict(list)
    for r in csv.DictReader(open(a.tsv), delimiter='\t'):
        if r['status'] in ('COMPLETED', 'CACHED') and r['duration'] and r['realtime']:
            cpu, rss = tr.get(r['name'], (None, None)); rc, rm = requested(r['name'])
            g[(r['process'], r['machine'])].append((float(r['realtime']) / 60, float(r['duration']) / 60, cpu, rss, rc, rm))
    new = []
    for (proc, mach), v in g.items():
        rc, rm = med(x[4] for x in v), med(x[5] for x in v)
        thr = f"{flags[proc]} {rc:.0f}" if proc in flags and rc else ''
        new.append(make_row(proc, a.label, a.date, a.source, mach, len(v), med(x[0] for x in v), med(x[1] for x in v), med(x[2] for x in v),
                            max([x[3] or 0 for x in v]), step_hours=sum(x[1] for x in v) / 60, threads=thr, req_cpus=rc, req_mem=rm))
    upsert(a.file, new); print(f'{len(new)} rows imported for {a.label}')

def cmd_add(a):
    if a.from_trace:
        rows = [r for r in csv.DictReader(open(a.from_trace), delimiter='\t') if a.match in r['name'] and r['status'] in ('COMPLETED', 'CACHED')]
        if not rows: sys.exit(f'no COMPLETED task with {a.match!r} in {a.from_trace}')
        tool = med(minutes(r['realtime']) for r in rows); total = med(minutes(r['duration']) for r in rows)
        cores = med(float(r['%cpu'].rstrip('%')) / 100 if r['%cpu'] not in ('-', '') else None for r in rows)
        peak = max(gib(r['peak_rss']) or 0 for r in rows); n = len(rows)
    else:
        tool, total, cores, peak, n = a.tool_min, a.total_min, a.cores, a.peak_gib, a.n
    notes = a.notes
    if a.step_n:  # a replica measured on fewer tasks than the production step has: project the step cost so rows of one program are comparable
        notes = (notes + '; ' if notes else '') + f'step $ projected from {n} measured task(s) to {a.step_n}'
    upsert(a.file, [make_row(a.program, a.label, a.date, a.source, a.machine, n, tool, total, cores, peak, threads=a.threads,
                             req_cpus=a.req_cpus, req_mem=a.req_mem_gb, notes=notes, outcome=a.outcome,
                             step_hours=(total * a.step_n / 60 if a.step_n and total else None))])
    print('row added/updated')

def cmd_apply(a):
    """JSON list of {program, label, outcome, notes}: set the decision/notes of existing rows (notes are appended)."""
    rows = read(a.file); hit = 0
    for e in json.load(open(a.json)):
        for r in rows:
            if r['program'] == e['program'] and r['label'] == e['label']:
                if 'outcome' in e: r['outcome'] = e['outcome']
                if e.get('notes'): r['notes'] = (r.get('notes', '') + '; ' if r.get('notes') else '') + e['notes']
                hit += 1
    write(a.file, rows); print(f'{hit} rows updated')

def cmd_render(a):
    """Rewrite the block between <!-- EXPERIMENTS:START --> and <!-- EXPERIMENTS:END --> in the markdown log with the table: programs that have a recorded decision
    (outcome), program name repeated on each row, ordered by latest step cost.  A row is shown when its setting (machine, requested CPUs and memory, threads) differs from the
    previous test of that program, or when it has an outcome; a repeat measurement of an unchanged setting is only in the TSV."""
    rows = read(a.file); by = collections.defaultdict(list)
    for r in rows: by[r['program']].append(r)
    keep = [p for p, rs in by.items() if any(r.get('outcome') for r in rs)]
    latest = lambda rs: max(rs, key=lambda r: (r['date'], r['label']))
    keep.sort(key=lambda p: -float(latest(by[p])['step_cost'] or 0))
    out = ['| ' + ' | '.join(SHOW) + ' |', '|' + '---|' * len(SHOW)]
    for p in keep:
        prev = None
        for r in sorted(by[p], key=lambda r: (r['date'], r['label'])):
            setting = (r['machine'], r['req_cpus'], r['req_mem_gb'], r['threads'])
            if setting != prev or r.get('outcome'): out.append('| ' + ' | '.join(r.get(c, '') for c in SHOW) + ' |')
            prev = setting
    block = ('<!-- EXPERIMENTS:START (generated by experiments.py render from ~/vm_tuning_data/experiments.tsv; edit the TSV, not this block) -->\n'
             + '\n'.join(out) + '\n<!-- EXPERIMENTS:END -->')
    md = open(a.md).read()
    s0, s1 = md.index('<!-- EXPERIMENTS:START'), md.index('<!-- EXPERIMENTS:END -->') + len('<!-- EXPERIMENTS:END -->')
    open(a.md, 'w').write(md[:s0] + block + md[s1:])
    print(f'{len(keep)} programs, {len(out) - 2} rows written to {a.md}')

def cmd_show(a):
    rows = [r for r in read(a.file) if re.search(a.program, r['program']) and re.search(a.label, r['label'])]
    cols = COLS if a.all else SHOW
    print('| ' + ' | '.join(cols) + ' |\n|' + '---|' * len(cols))
    for r in rows: print('| ' + ' | '.join(r[c] for c in cols) + ' |')

ap = argparse.ArgumentParser(); ap.add_argument('--file', default=DEFAULT)
sub = ap.add_subparsers(dest='cmd', required=True)
s = sub.add_parser('show'); s.add_argument('--program', default=''); s.add_argument('--label', default=''); s.add_argument('--all', action='store_true')
s = sub.add_parser('import-run'); s.add_argument('--label', required=True); s.add_argument('--date', required=True); s.add_argument('--tsv', required=True)
s.add_argument('--trace', nargs='+', required=True); s.add_argument('--source', default='full run'); s.add_argument('--cache'); s.add_argument('--threads', action='append', default=[])
s = sub.add_parser('add')
for k in ('program', 'label', 'machine'): s.add_argument('--' + k, required=True)
s.add_argument('--date', default=''); s.add_argument('--source', default='replica'); s.add_argument('--threads', default=''); s.add_argument('--req-cpus', type=float)
s.add_argument('--req-mem-gb', type=float); s.add_argument('--notes', default=''); s.add_argument('--outcome', default=''); s.add_argument('--from-trace'); s.add_argument('--match', default='')
s.add_argument('--tool-min', type=float); s.add_argument('--total-min', type=float); s.add_argument('--cores', type=float); s.add_argument('--peak-gib', type=float)
s.add_argument('--n', type=int, default=1); s.add_argument('--step-n', type=int, help='production task count of the step, to project step_cost for a replica')
s = sub.add_parser('apply'); s.add_argument('--json', required=True)
s = sub.add_parser('render'); s.add_argument('--md', default=os.path.expanduser('~/vm_tuning_results.md'))
a = ap.parse_args()
{'show': cmd_show, 'import-run': cmd_import, 'add': cmd_add, 'apply': cmd_apply, 'render': cmd_render}[a.cmd](a)
