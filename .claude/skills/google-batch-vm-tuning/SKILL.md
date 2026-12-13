---
name: google-batch-vm-tuning
description: Tune Google Batch cost for this pipeline. Whole-pipeline level - compare full runs per process (machine, tool time, cost per task, cores and memory used, critical path) and decide per step. Single-process level - empirically compare machine shapes and thread settings with a replica of one production task and report tool time, total time and whole-machine cost. Use when tuning VM sizes or resource requests in conf/google/resources.config, analysing pipeline cost, or investigating why a Batch task runs long after the tool ends.
---

# Google Batch VM tuning (timing and cost only)

Goal: lower cost per full run, and shorten wall clock only where a step is on the critical path. A change in CPUs pays off only if the task time falls about in proportion
(2x CPUs must roughly halve it). Output correctness is not checked here.

## The records (read first, update always)

- **Log.** `~/vm_tuning_results.md` holds the generated experiment table (between `<!-- EXPERIMENTS:START/END -->`; refresh with `scripts/experiments.py render`, never hand-edit), the critical path, the full-run list and open items. Read it
  before analysing or proposing a test for any program, so nothing is repeated. Also look for earlier local benchmarks of the tool in `~/*_tuning_plan.md`.
- **Experiment table.** `~/vm_tuning_data/experiments.tsv`: ONE ROW PER TEST OF A PROGRAM, the program name repeated on every row (e.g. STAR_ALIGN has a row for the 1-thread run,
  the 12-thread n2-highmem-16 run, the 16-thread n2-standard-16 run, each replica). A row holds the settings (machine, vCPUs, VM GB, requested CPUs and memory, threads), the results (n tasks,
  tool and total minutes), the cost (price per hour, cost per task, step cost) and the efficiency (cores used and % of vCPUs, peak GiB and % of VM GB). To compare a program, select its rows:
  `scripts/experiments.py show --program REGEX`. Add rows after every run or replica: `import-run` (a whole full run, one row per process; give `--cache` for the requested CPUs/memory and
  `--threads PROG=--flag` only where the module passed CPUs to that flag in that run), `add` (one replica from a harness trace, or by hand for an older result; give `--step-n` = the step's production task count so its step $ is projected and comparable with full-run rows). Leave `threads` blank when unknown.
  Compare tests of one program by step $ (every test then covers the same shards), so the default view omits n and $/task.
- **Data.** Traces, `*_tasks.tsv`, job caches and copied logs go in `~/vm_tuning_data/<run or experiment>/`.
- **Rationale for the repo's settings** lives in `conf/google/README.md`; keep `conf/google/resources.config` terse (settings and one-line labels).

## The report: one table, always the same columns

Lead every report with ONE table of every step whose machine changed, then a table of steps still over-provisioned; explanations and caveats come after, briefly.
Columns (fixed; add columns, never drop one): Step, n, Machine before -> after, Tool min, Speedup, $/task, Cores used, Peak GiB, Step $, Critical path, Verdict.
Generate it with `scripts/summary_table.py` (see "Comparing two full runs") and fill in the Verdict yourself. The script's Hint is only a rule (cost up means revert unless the step
is on the critical path or needed); a critical step's speedup is wall clock, a non-critical step's is only cost.
Cores used is a whole-task average: a step with short multithreaded bursts reads low but can still gain from more cores, so before shrinking a critical-path step check the Fusion
time series (`.fusion/metrics.jsonl.gz` in the work dir).

## Rules

- Dry-run first (`run_host_test.sh` without `--launch` is `-preview`); launch only when the user says to.
- Follow the repo's resource rules: do not touch `conf/base.config` or add labels; lab tuning goes in `conf/google/resources.config` (one `withName` block per machine shape).
- Never delete logs. Delete large outputs only after the logs are copied (step 9), and only the outputs of your own test runs.
- Local-executor processes (WRITE_PROPERTIES, SEND_EMAIL, CHECK_BARCODE_ACCEPTANCE_RATE) run on the head node: never give them blocks or more memory than the head node has.
- n2 shapes are 2, 4, 8, 16, 32, 48, 64, 80, 96, 128 CPUs only (no 6-CPU shape); machine types must be EXACT (`n2-standard-4`), because wildcards are ignored when Cloud Info is off.
  n2-standard = 4 GB/vCPU, n2-highmem = 8 GB/vCPU, n2-highcpu = 1 GB/vCPU.
- Hidden thread options of Drop-seq tools are shown with `<Program> --showHidden true --help`; read the tool's documented scaling limits before testing more threads.

## Comparing two full runs (what changed per step, and was it waiting?)

1. Get every `pipeline_info/execution_trace_*.txt` of each run (a resumed run has several; CACHED rows repeat earlier tasks and are fine) and the NEW run's `pipeline_dag_*.html`
   (the last one of a resumed run). Ignore files of cancelled launches in the same directory.
2. `python3 -I scripts/job_timeline.py TRACE [TRACE2 ...] --out RUN_tasks.tsv --cache job_cache_RUN`: one read-only `gcloud batch jobs describe` per task, cached. Run it soon after the
   run ends (Batch eventually removes jobs; Cloud Logging keeps 30 days). It gives machine, disk, duration, realtime and, from the Batch status events, `queue` (job created -> SCHEDULED:
   waiting for capacity) and `provision` (SCHEDULED -> RUNNING: VM boot, normally 1-2 min).
3. `python3 -I scripts/compare_runs.py BASE_tasks.tsv NEW_tasks.tsv --labels base new [--group 'LABEL=PROC1+PROC2']` sorts steps by the change in total task hours and splits the change in
   the median task into tool time, VM wait and other (Fusion upload etc.). Use `--group` when a module was replaced between runs.
4. **The report table:** `python3 -I scripts/summary_table.py --base-tsv BASE_tasks.tsv --base-trace BASE_TRACE... --new-tsv NEW_tasks.tsv --new-trace NEW_TRACE... --labels base new [--group ...] --dag NEW_DAG.html`.
   It reads %cpu and peak_rss from the traces, machines and times from the tasks.tsv files. `--dag` adds the Critical path column: CRITICAL = on the longest path through the pipeline,
   near/no = minutes of slack. It is approximate (a step weighs its slowest task, shards are assumed parallel, queueing is ignored).
5. Read it: a big tool-time change with ~0 wait is a real change (usually CPUs; check the machine columns); a big wait or max queue is waiting for a VM (so far only GPU CellBender);
   compare MEDIANS per step; judge a CPU change by cost (break-even = new price per hour / old price per hour), not speed.
6. Record: experiment table (`scripts/experiments.py import-run` / `add`, then `apply` outcomes and `render`), data in `~/vm_tuning_data/`.

Comparisons are misleading when software changed between runs (rebuilt images), inputs differ (VCF vs BCF), tasks were retried (a FAILED row followed by a COMPLETED row of the same name),
or Batch jobs no longer exist (machine shows blank). Whole-pipeline costing from a single trace: `scripts/cost_by_process.py` and `references/pipeline-tuning.md` (billing facts, how a request
becomes an n2 machine, sizing rules, how to rank by cost).

## Single-process replica test

Goal: run the same real input on several machine shapes or thread settings with the PRODUCTION scratch disk and compare `realtime` (tool time), `duration` (total, what Batch bills) and
whole-machine cost.

**Why the disk matters.** A task keeps running after the tool ends because Fusion uploads the output to the bucket (about 60-66 MB/s per large file). Whether that tail shows depends
on the scratch disk. FGUMI_ZIPPER, one shard, n2-standard-4: with a 375 GB local SSD (Fusion's default when no disk is set) the tool took 32 min plus a 30 min upload tail (64 total); with the
production 100 GB pd-balanced it took 49.5 min plus 8.5 min (59.5 total; the production run itself 56.5). A big disk lets the whole output sit in Fusion's cache; the production disk does not, so
the tool slows and the upload overlaps it. Always test with the production disk: the harness sets `disk = [request: '100 GB', type: 'pd-balanced']`; confirm with `gcloud batch jobs describe`
that the job shows `scratch` = 100 GB pd-balanced. The disk comes from the Seqera compute environment, not from `nextflow.config`.

**Harness files (throw-away; kept OUTSIDE the repo).** Per-experiment harnesses live in `~/vm_tuning_data/harness/<name>/` (`split_bam`, `assign_cells`, `star`: one task per run id; machine,
CPUs, memory and thread arguments per id in `params.runs` of `host_test.config`, read in the `withName` block through `meta.id` or `libraryName`).
Never commit harnesses or their traces and logs; general-purpose scripts (`scripts/`) stay in the skill. To tune another process copy the closest harness into a new directory under `~/vm_tuning_data/harness/`; its `include` and `includeConfig` use
absolute paths into the repo checkout. Change the `include`, the real inputs, the call and the `withName` block. The module must exist on the checked-out branch. Give the harness the same arguments as
production, including extra arguments from `conf/modules.config`. (The repo's `harness/` is the original FGUMI_ZIPPER example.)

**Steps**
1. Pick the production task: from `pipeline_info/execution_trace_*.txt` the median shard (or, for a memory-fit question, the shard with the highest peak RSS). The row gives hash, native_id
   (= Batch job name), `duration`, `realtime`. Production trace times are UTC; a laptop run's trace is local time.
2. Find its REAL inputs: the files in a task work dir are stubs. Take the work dir from the Batch job JSON (`/fusion/gs/<bucket>/.../work/xx/yyyy` in the runnable) and read `.command.sh`,
   `.fusion.symlinks` and the `"parent":"/gs/..."` lines of `.fusion.log`; `gcloud storage ls -l` the parents to find each input file and check that it still exists. Use the same shard so
   record counts match.
3. Copy the production shape: `gcloud batch jobs describe <native_id> --project=bican-um1-mccarroll --location=us-central1 --format=json` gives machine type, `disks`, `computeResource`
   (cpuMilli, memoryMib), `maxRunDuration`. Keep the same memory request (tools derive their heap or `-m` from it). Do not use `gcloud batch jobs list` (very slow); get job names from the trace
   or `.nextflow.log` ("Submitted process").
4. Validate the replica first: run one task with the production shape and exact production command. Accept it if `realtime` and `duration` are within about 10% of the production task
   (production shards vary about +/-6%). If not, find the difference (disk, inputs, memory request) before comparing variants.
5. Run the matrix: one task per variant, everything else fixed, `reps=1` unless noise matters (then replicate the best candidates). Retries are off, so an out-of-memory failure is a result.
   A request of N GB on an n2-standard-N/4 is accepted (the VM shows 15.6 GiB for 16 GB). Verify each task's `.command.sh` shows the intended arguments.
6. Launch with `NXF_ANSI_LOG=false nohup caffeinate -i ./run_host_test.sh --launch ... > run.log 2>&1 < /dev/null &`. Wait by PID (`while kill -0 <pid> ...`); do NOT use
   `pgrep -f "nextflow.*..."` in a wait loop (it matches its own command line).
7. Summarize: `python3 -I scripts/summarize_trace.py trace.txt` (machine, disk, tool time, total, gap, cost per task). Cost is whole machine x `duration` at us-central1 on-demand prices:
   n2 core $0.03161/h, RAM $0.00424/GiB-h, balanced PD $0.10/GiB-month, external IP $0.005/VM-hour (reproduced a bill within 1%; re-check against the current price list). Do not use Seqera's
   per-task cost (about 35% low). Add the rows with `scripts/experiments.py add --from-trace trace.txt --match ID ...`.
8. Optional: split start / tool / end gap from Cloud Logging. `duration - realtime` = start gap (1.5-2 min of VM provisioning) + end gap (Fusion upload).
9. Preserve the logs, then free the outputs. Per task copy: `.command.sh .command.log .command.err .command.trace .exitcode .fusion.log .fusion.symlinks`
   (and `.fusion/trace.json .fusion/metrics.jsonl.gz` if present), the Batch job JSON, the trace and Cloud Logging exports (note: these are dotfiles; `ls -a`). Then delete only the big output
   files (BAM etc.) of the test from the work dir; leave the logs there. A tool's own progress lines in `.command.err` give its rate over time.

## Where the logs are

- **Cloud Logging** (project bican-um1-mccarroll, retention 30 days, no export sink, so export what you want to keep):
  `gcloud logging read 'logName:"batch_task_logs" AND labels.job_uid:"nf-<first 8 hex of the work-dir hash>"' --project=bican-um1-mccarroll --order=asc --format='value(timestamp,textPayload)'`.
  `batch_task_logs` has stdout/stderr (Fusion banner, tool progress with timestamps); `batch_agent_logs` has agent heartbeats only. The project also holds other pipelines' logs, so
  always filter by job_uid. Logs Explorer: https://console.cloud.google.com/logs/query?project=bican-um1-mccarroll
- **Work dir** (kept): `.fusion.log` (Fusion's debug log, written when the task ends) and the other files in step 9.
- Timeline from the exports: submit = trace `submit`; first line containing `seqera-fusion` = Fusion up; first tool line = tool start; last tool line = tool end; output object appears in
  the bucket; task complete = submit + `duration`.

## Pitfalls

- `.fusion/trace.json` can be stale; use Cloud Logging for progress. The mtimes of `.command.begin`, `.command.log`, `.exitcode` are when Fusion uploaded them (at tool end).
- Fusion's own log lines do not appear in Cloud Logging except the startup banner; `.fusion.log` is the place, and only after the task ends.
- `%cpu` on a single harness task can be implausible (a 1555% reading on 4 vCPUs); full-run traces looked sane.
- A harness writes `trace.txt` and `.nextflow.log` into the launch directory and `.nextflow.log` is rotated on every run: use one directory per experiment.
- The same shard of different STAR runs can have different record counts, so always use the production run's own inputs.
- A resumed Seqera run has a new workflow id; look up task work dirs from the Batch job JSON or the resume's trace, not from the original workflow id.
