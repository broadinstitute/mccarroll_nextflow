---
name: google-batch-vm-tuning
description: Tune Google Batch cost for this pipeline. Whole-pipeline level - recompute cost per process from a run trace, size cpus/memory requests to n2 machine shapes, pick candidate changes. Single-process level - empirically compare machine shapes (n2-standard vs n2-highcpu vs n2-highmem, CPUs, memory) with a small replica of the production task and report tool time, total time and whole-machine cost. Use when tuning VM sizes or resource requests in conf/google/resources.config, analysing pipeline cost, or investigating why a Batch task runs long after the tool ends.
---

# Google Batch VM tuning (timing and cost only)

Two complementary levels. **Whole pipeline**: read `references/pipeline-tuning.md` first (goal is cost per run, billing facts, how a request
becomes an n2 machine, sizing rules, candidate changes, and `scripts/cost_by_process.py` to cost a full-run trace per process). It tells you
which processes are worth tuning (rank by cost first; efficiency percentages matter only for the expensive steps, see "Rank by cost first" there). **One process**: the harness below measures real machine shapes for that process with Fusion and the
production disk, to confirm or reject a sizing change.

Goal of the single-process test: for one process, run the same input on several machine shapes with the PRODUCTION scratch disk and compare `realtime`
(tool time), `duration` (total, what Batch bills) and whole-machine cost. Output correctness is not checked.

Files here: `harness/` (host_test.nf, host_test.config, run_host_test.sh), `scripts/summarize_trace.py` (per-task), `scripts/cost_by_process.py` (whole run), `references/pipeline-tuning.md`.
The harness example is FGUMI_ZIPPER; to tune another process change the `include`, the inputs and the call in `host_test.nf`
and the `withName` block in `host_test.config`. The module must exist on the checked-out branch.

The repo's current settings and the reasons for them (machineType rule, retry codes, experimental settings, why each block is what it is) are in `conf/google/README.md`; keep
conf/google/resources.config itself terse (settings and one-line labels) and put rationale in that README or the user's tuning log.

Rules: dry-run first (`run_host_test.sh` without `--launch` is `-preview`); the user decides when to launch. Never delete the
logs; delete only large outputs, and only after the logs are copied (below). Follow the repo's resource-label rules (do not
touch base.config or add labels; lab tuning goes in conf/google/resources.config).

## Why the disk matters (the key finding, 2026-12-11)

A task keeps running after the tool ends because Fusion uploads the output to the bucket (about 60-66 MB/s; a 114 GB output
takes about 30 min). Whether you SEE that tail depends on the scratch disk. FGUMI_ZIPPER shard .8, n2-standard-4, same module:

| scratch disk | tool time | end gap | total |
|---|---|---|---|
| 375 GB local SSD (Fusion default when no disk is set) | 32 m | 30 m | 64 m |
| 100 GB pd-balanced (production, from the compute environment) | 49.5 m | 8.5 m | 59.5 m |
| production run itself | 48.5 m | 6.4 m | 56.5 m |

With the big local SSD the whole output fits in Fusion's cache, so the tool finishes fast and the upload is a tail. With the 100 GB
disk the output does not fit, so the sort slows down and the upload overlaps it. The sort spills (`-T /tmp`) and Fusion's read
cache also share this disk. So: ALWAYS test with the production disk, or the timings do not transfer. The harness sets
`disk = [request: '100 GB', type: 'pd-balanced']`; confirm with `gcloud batch jobs describe` that the job shows
`scratch` = 100 GB pd-balanced mounted at /tmp. The disk is NOT in nextflow.config; it comes from the Seqera compute environment.

## Steps

1. **Pick the production task.** From the production run's `pipeline_info/execution_trace_*.txt` choose the slowest or largest
   task of the process. Its trace row gives hash, native_id (= Batch job name), `duration`, `realtime`. Production trace times
   are UTC (Seqera head node); a laptop run's trace is local time.
2. **Find its REAL inputs.** The files in the task work dir are stubs. The real paths are in the work dir's `.fusion.log`
   (`"parent":"/gs/<bucket>/..."` lines) and `.command.sh`; `gcloud storage ls -l` them to check they still exist. Work dirs may be
   cleaned up eventually. Use the same shard so record counts match.
3. **Copy the production shape.** `gcloud batch jobs describe <native_id> --project=bican-um1-mccarroll --location=us-central1 --format=json`:
   machine type, `disks` (size and type), `computeResource` (cpuMilli, memoryMib), `maxRunDuration`. Set `params.hosts` to
   `<machine>:<cpus>:<memGB>` with the same memory request (tools such as fgumi derive `-m` from it). Do not use `gcloud batch jobs list`
   (very slow); get job names from the trace or `.nextflow.log` ("Submitted process").
4. **Validate the replica first.** Run one task with the production shape. Accept it if `realtime` and `duration` are within 10% of the
   production task (the 12 production shards of the FGUMI run varied about +/-6% on tool time) and the gap is in the production range.
   If not, stop and find the difference (disk, inputs, memory request) before comparing machines.
5. **Run the matrix.** `--hosts n2-standard-8:8:32,n2-highcpu-8:8:8,n2-highmem-4:4:32` etc.; one task per entry; keep disk, inputs and
   everything else fixed; `reps=1` unless run-to-run noise matters (it is not measured by default; replicate the best candidates).
   Machine types must be EXACT (`n2-standard-4`); a wildcard such as `n2-*` is silently ignored because Cloud Info is off. Shapes:
   n2-standard = 4 GB/vCPU, n2-highmem = 8 GB/vCPU, n2-highcpu = 1 GB/vCPU. Retries are off, so an out-of-memory failure is a result.
   A request of N GB on an n2-standard-4 is accepted (the VM shows 15.6 GiB).
6. **Wait correctly.** Watch the Nextflow process by PID (`while kill -0 <pid> ...`). Do NOT use `pgrep -f "nextflow.*..."` in the wait
   loop: it matches its own command line and never exits. Launch with `NXF_ANSI_LOG=false nohup caffeinate -i ./run_host_test.sh --launch ... > run.log 2>&1 < /dev/null &`.
7. **Summarize.** `python3 -I scripts/summarize_trace.py trace.txt` prints machine, disk, tool time, total, gap and cost per task.
   Cost is whole machine x `duration` at us-central1 on-demand prices: n2 core $0.03161/h, RAM $0.00424/GiB-h, balanced PD
   $0.10/GiB-month, external IP $0.005/VM-hour (these reproduced a bill within 1%, see references/pipeline-tuning.md; re-check
   against the current price list before relying on them). Do not use Seqera's per-task cost: it prices requested CPUs x realtime and
   comes out about 35% low. Optimize cost, not speed: doubling CPUs must about halve the runtime to pay off.
8. **Split start / tool / end gap (optional)** from Cloud Logging (below). `duration - realtime` = start gap (about 1.5-2 min of VM
   provisioning) + end gap (Fusion upload).
9. **Preserve the logs, then free the outputs.** Copy per task, into a folder you keep: `.command.sh .command.log .command.err .command.trace
   .exitcode .fusion.log .fusion.symlinks .fusion/trace.json .fusion/metrics.jsonl.gz`, the Batch job JSON, the trace and Cloud Logging
   exports. Then delete only the big output files (BAM etc.) from the work dir; leave the logs there.

## Comparing two full runs (what changed per step, and was it waiting?)

Use this after a full pipeline run to see which steps got slower or faster between two configurations, and whether the extra time is the tool, waiting for a VM, or Fusion upload.
1. Get every `pipeline_info/execution_trace_*.txt` of each run (a resumed run has several; CACHED rows repeat earlier tasks and are fine).
2. `python3 -I scripts/job_timeline.py TRACE [TRACE2 ...] --out RUN_tasks.tsv --cache job_cache_RUN` (one read-only `gcloud batch jobs describe` per task, cached; run it soon after the
   run ends, because Batch eventually removes jobs and Cloud Logging keeps 30 days). It gives machine, disk, duration, realtime and, from the Batch status events, `queue`
   (job created -> SCHEDULED: waiting for capacity) and `provision` (SCHEDULED -> RUNNING: VM boot, normally 1-2 min).
3. `python3 -I scripts/compare_runs.py BASE_tasks.tsv NEW_tasks.tsv --labels base new [--group 'LABEL=PROC1+PROC2']` sorts steps by the change in total task hours and splits the change in the
   median task into tool time, VM wait and other (Fusion upload etc.). Use `--group` when a module was replaced between runs (e.g. PICARD_SORTSAM + GATK4_MERGEBAMALIGNMENT vs FGUMI_ZIPPER).
4. Read it: a big `d tool` with ~0 `d wait` is a genuinely slower step (usually fewer CPUs; check the machine columns); a big `d wait` or `max q` is waiting for a VM (so far only GPU CellBender);
   compare MEDIANS per step; judge a CPU change by cost, not speed (see references/pipeline-tuning.md).
5. Record the result in the user's tuning log (`~/vm_tuning_results.md`) and keep the `*_tasks.tsv` and traces in `~/vm_tuning_data/<run>/`.
Caveats that make comparisons misleading: software changes between runs (rebuilt docker images), different input files (VCF vs BCF), failed-then-retried tasks (FAILED row followed by a COMPLETED row of the same name),
and Batch jobs that no longer exist (machine type shows blank).

## Where the logs are

- **Cloud Logging** (project bican-um1-mccarroll, retention 30 days, no export sink, so export what you want to keep):
  `gcloud logging read 'logName:"batch_task_logs" AND labels.job_uid:"nf-<first 8 hex of the work-dir hash>"' --project=bican-um1-mccarroll --order=asc --format='value(timestamp,textPayload)'`.
  `batch_task_logs` has the stdout/stderr (Fusion banner, tool progress with timestamps); `batch_agent_logs` has agent heartbeats only.
  The project also holds other pipelines' logs, so always filter by job_uid. Logs Explorer: https://console.cloud.google.com/logs/query?project=bican-um1-mccarroll
- **Work dir** (kept): `.fusion.log` (Fusion's debug log, written when the task ends) and the other files in step 9.
- Timeline from the exports: submit = trace `submit`; first line containing `seqera-fusion` = Fusion up; first tool line = tool start;
  last tool line (for fgumi: the final `Sorting BAM completed`) = tool end; output object appears in the bucket; task complete = submit + `duration`.

## Pitfalls

- `.fusion/trace.json` can be stale (one copy stopped updating 2 minutes in). Use Cloud Logging for progress.
- The mtimes of `.command.begin`, `.command.log`, `.exitcode` are when Fusion uploaded them (at tool end), not when the script started.
- Fusion's own log lines do not appear in Cloud Logging except the startup banner; `.fusion.log` is the place, and only after the task ends.
- Local-executor processes (WRITE_PROPERTIES, SEND_EMAIL, CHECK_BARCODE_ACCEPTANCE_RATE) run on the head node; never give them blocks.
- The harness writes `trace.txt` and `.nextflow.log` into the launch directory; copy the harness directory for each experiment so
  nothing is overwritten (`.nextflow.log` is rotated on every run), and do not commit those files.
- Different STAR runs of the same shard have different record counts (434.0M vs 426.9M), so use the production run's own inputs.
