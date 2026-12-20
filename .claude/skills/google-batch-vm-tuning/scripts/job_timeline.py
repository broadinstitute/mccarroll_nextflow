#!/usr/bin/env python3
"""Per-task Batch timeline for a Nextflow trace: machine, disk, and where the wall time went.

usage: job_timeline.py TRACE.txt [TRACE2.txt ...] --out TASKS.tsv [--cache DIR] [--jobs 12] [--project P] [--location L]
Reads COMPLETED and CACHED rows (CACHED rows of a resumed run repeat the original task; when several traces are given a task
(same name) keeps its last row).  Runs `gcloud batch jobs describe` once per Batch task (read-only, cached as JSON in --cache,
so a rerun is free) and writes one TSV row per task:
  process name status machine disk submit duration realtime queue provision run end_gap
  queue     = job created -> SCHEDULED   (waiting for Batch/capacity/quota; "waiting for a VM")
  provision = SCHEDULED -> RUNNING       (VM boot + image pull, normally 1-2 min)
  run       = RUNNING -> finished (Batch runDuration; includes Fusion upload after the script exits)
Compare duration - realtime (start + end gap) with these.  Seconds everywhere.  Local-executor tasks (native_id '-') are skipped.  Jobs deleted by Batch give empty machine/queue cells.
"""
import argparse, csv, json, os, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime

def secs(s):
    t = 0.0
    for n, u in re.findall(r'([\d.]+)\s*(ms|d|h|m|s)', s or ''):
        t += float(n) * {'ms': 0.001, 'd': 86400, 'h': 3600, 'm': 60, 's': 1}[u]
    return t

def ts(s):  # '2026-12-10T22:49:02.464563541Z' -> aware datetime (fromisoformat takes at most microseconds)
    return datetime.fromisoformat(re.sub(r'(\.\d{6})\d*Z$', r'\1+00:00', s) if '.' in s else s.replace('Z', '+00:00'))

ap = argparse.ArgumentParser()
ap.add_argument('traces', nargs='+'); ap.add_argument('--out', required=True); ap.add_argument('--cache', default='job_cache')
ap.add_argument('--jobs', type=int, default=12); ap.add_argument('--project', default='bican-um1-mccarroll')
ap.add_argument('--location', default='us-central1')
a = ap.parse_args(); os.makedirs(a.cache, exist_ok=True)

tasks = {}
for t in a.traces:
    for r in csv.DictReader(open(t), delimiter='\t'):
        if r['status'] in ('COMPLETED', 'CACHED') and r['native_id'] not in ('-', ''):
            tasks[r['name']] = r

def fetch(r):
    job = r['native_id'].split('/')[0]; f = f"{a.cache}/{job}.json"
    if not os.path.exists(f):
        d = subprocess.run(['gcloud', 'batch', 'jobs', 'describe', job, '--project', a.project, '--location', a.location, '--format=json'],
                           capture_output=True, text=True)
        open(f, 'w').write(d.stdout if d.returncode == 0 else '{}')
    return r, json.load(open(f))

def row(r, j):
    proc = r['name'].split(' (')[0].split(':')[-1]
    pol = (j.get('allocationPolicy', {}).get('instances') or [{}])[0].get('policy', {})
    dk = (pol.get('disks') or [{}])[0].get('newDisk', {})
    ev = {}
    for e in j.get('status', {}).get('statusEvents', []):
        m = re.search(r'from (\w+) to (\w+)', e.get('description', ''))
        if m and e['type'] == 'STATUS_CHANGED': ev[m.group(2)] = ts(e['eventTime'])
    c = ts(j['createTime']) if j.get('createTime') else None
    q = (ev['SCHEDULED'] - c).total_seconds() if c and 'SCHEDULED' in ev else ''
    p = (ev['RUNNING'] - ev['SCHEDULED']).total_seconds() if 'RUNNING' in ev and 'SCHEDULED' in ev else ''
    run = float(j['status']['runDuration'].rstrip('s')) if j.get('status', {}).get('runDuration') else ''
    return [proc, r['name'], r['status'], pol.get('machineType', ''), f"{dk.get('sizeGb','')}{dk.get('type','')}", r['submit'],
            secs(r['duration']), secs(r['realtime']), q, p, run]

with ThreadPoolExecutor(a.jobs) as ex, open(a.out, 'w') as o:
    o.write('\t'.join('process name status machine disk submit duration realtime queue provision run'.split()) + '\n')
    for r, j in ex.map(fetch, tasks.values()):
        o.write('\t'.join(str(x) for x in row(r, j)) + '\n')
print(f"{len(tasks)} tasks -> {a.out}", file=sys.stderr)
