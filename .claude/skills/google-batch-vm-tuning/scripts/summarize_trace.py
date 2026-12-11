#!/usr/bin/env python3
"""Summarize a Nextflow trace (from the harness or a pipeline run): machine shape, tool time, total, gap, cost.

usage: summarize_trace.py TRACE.txt [--process REGEX] [--project P] [--location L]
Needs trace columns name,status,duration,realtime,native_id (the harness trace has them; pipeline_info/execution_trace_*.txt too).
Calls `gcloud batch jobs describe` once per task for the machine type and disk.  Cost = whole machine x duration (NOT the
requested CPUs x realtime): vCPU + RAM + PD + external IP at us-central1 on-demand prices (see SKILL.md; verify before relying).
Gap = duration - realtime = start + end gap (see SKILL.md for splitting them from Cloud Logging).
"""
import argparse, csv, json, re, subprocess, sys

CORE, RAM, PD_MONTH_GB, IP_H = 0.03161, 0.00424, 0.10, 0.005   # n2 core $/h, $/GiB-h, balanced PD $/GiB-month, external IP $/h

def secs(s):
    t = 0
    for n, u in re.findall(r'([\d.]+)\s*(ms|d|h|m|s)', s or ''):
        t += float(n) * {'ms': 0.001, 'd': 86400, 'h': 3600, 'm': 60, 's': 1}[u]
    return t

def fmt(t):
    t = int(round(t)); return f"{t//3600}h{t%3600//60:02d}m{t%60:02d}s" if t >= 3600 else f"{t//60}m{t%60:02d}s"

def shape(mt):
    m = re.match(r'n2-(standard|highmem|highcpu)-(\d+)$', mt or '')
    if not m: return None
    n = int(m.group(2)); return n, n * {'standard': 4, 'highmem': 8, 'highcpu': 1}[m.group(1)]

ap = argparse.ArgumentParser(); ap.add_argument('trace'); ap.add_argument('--process', default='.')
ap.add_argument('--project', default='bican-um1-mccarroll'); ap.add_argument('--location', default='us-central1')
a = ap.parse_args()
rows = [r for r in csv.DictReader(open(a.trace), delimiter='\t') if re.search(a.process, r['name']) and r['status'] == 'COMPLETED']
print(f"{'task':58} {'machine':16} {'disk':14} {'tool':>9} {'total':>9} {'gap':>7} {'$/task':>7}")
for r in rows:
    job = r['native_id'].split('/')[0]
    d = subprocess.run(['gcloud', 'batch', 'jobs', 'describe', job, '--project', a.project, '--location', a.location, '--format=json'],
                       capture_output=True, text=True)
    mt = disk = '?'; cost = None
    if d.returncode == 0:
        j = json.loads(d.stdout); pol = j['allocationPolicy']['instances'][0]['policy']
        mt = pol.get('machineType', '?'); dk = (pol.get('disks') or [{}])[0].get('newDisk', {})
        disk = f"{dk.get('sizeGb','?')}G {dk.get('type','?')}"
        sh = shape(mt)
        if sh:
            h = secs(r['duration']) / 3600
            pd = float(dk.get('sizeGb', 0)) * PD_MONTH_GB / 730 if 'pd' in dk.get('type', '') else 0
            cost = (sh[0] * CORE + sh[1] * RAM + pd + IP_H) * h
    tool, total = secs(r['realtime']), secs(r['duration'])
    print(f"{r['name'][:58]:58} {mt:16} {disk:14} {fmt(tool):>9} {fmt(total):>9} {fmt(total-tool):>7} {('%.2f' % cost) if cost else '?':>7}")
