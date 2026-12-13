# Whole-pipeline cost tuning (the level above one-process VM tests)

Goal: lower cost per full run, not wall time. More CPUs pay off only if the runtime drops about in proportion (2x CPUs must roughly
halve it). Work top-down: (1) recompute cost per process from a fresh full-run trace, (2) right-size every request to an n2 shape,
(3) for the few expensive or odd processes, run the single-process harness in SKILL.md to measure machine shapes with real Fusion and the
production disk. Dollar figures go stale quickly because the pipeline changes; recompute them, do not quote old ones.

## Billing facts (checked against the billing report)
- Google Batch rounds each request up to a predefined machine type and bills the WHOLE machine for task `duration` (VM startup and any
  Fusion upload after the script exits are included). Leftover CPUs and memory are free to use; shapes that match a machine type avoid paying for them.
- Jobs checked were on-demand, not SPOT.
- Seqera's per-task cost is about 35% low (requested CPUs x realtime, not the machine). Use whole machine x duration for dollars; Seqera is fine only
  for comparing runs measured the same way.
- Unit prices that reproduced the bill within 1% (us-central1 on-demand): n2/n1 core $0.03161/h, RAM $0.00424/GiB-h, T4 $0.35/h,
  balanced PD $0.10/GiB-month (100 GB per VM), external IP $0.005/VM-hour. No discounts.
- The billing report is account-wide (includes production on Custom/E2); in a BigQuery billing export, `batch-job-id LIKE 'nf-%'` isolates Nextflow jobs.

## Task sizing for n2 VMs
Reference: https://docs.cloud.google.com/compute/docs/general-purpose-machines#n2-standard (n2-standard = 4 GB/vCPU, n2-highmem = 8 GB/vCPU).
The `process.machineType` closure in conf/google/resources.config turns a request into an exact VM (needed because NXF_CLOUDINFO_ENABLED=false makes wildcards inert):
  gb = task.memory in GiB; n = smallest of [2,4,8,16,32,48,64,80,96,128] with n >= task.cpus and gb <= 8*n;
  machine = n2-highcpu-n if gb <= n, else n2-standard-n if gb <= 4*n, else n2-highmem-n (else n2-highmem-128). CELLBENDER keeps its own n1 + T4 setting.
  Examples: 2 CPU / 2 GB -> n2-highcpu-2; 4 CPU / 16 GB -> n2-standard-4; 4 CPU / 28-32 GB -> n2-highmem-4; 8 CPU / 30 GB -> n2-standard-8. A 6-CPU request lands on an 8-CPU machine.
Measured:
- The request only SELECTS the VM; there is no per-task memory cap (cgroup memory.max = `max`). Only physical RAM kills a task.
- An n2-standard-4 exposes MemTotal 15.6 GiB (16 GB nominal); Batch accepted a 16 GB request on it.
- `task.cpus` also only selects the VM; a tool uses just the threads its module passes it.
- The VM's temp disk (`/tmp`, which is also Fusion's cache) is the 100 GB pd-balanced scratch disk from the compute environment. It is NOT a local SSD (a harness run without the production disk setting gets one, which is why timings must be measured with it). Size and test against pd-balanced (see SKILL.md, "Why the disk matters").
Rules:
1. Request cpus and memory that fill an n2 shape (e.g. 4 CPU / 16 GB), not a conservative fraction.
2. Each module then uses a fraction of the request as its budget. Java modules: `javaMemMb = task.memory * 0.8` (do not change the 80%).
   FGUMI_ZIPPER uses the same 80% as a pool split across its sorts: aligned 30%, unmapped 25% (2 threads), coordinate 45%.
   A request that is too small costs us (smaller heap, more spill) even without a cap.
3. Memory retries (`memory * task.attempt`) move to the next machine: 16 GB -> 32 GB = n2-highmem-4. CPUs are not scaled on retry.
4. Verify the machine a run used with Seqera or `gcloud batch jobs describe`, not the trace.
Per module: compare its request with the VM the closure picks and ask for the full shape; check peak_rss against the addressable memory of that shape
(about 97.5% of nominal); keep the module's own fraction. Follow the repo's label rules: no new labels, base.config untouched, per-process
`withName` blocks in conf/google/resources.config.

## Rank by cost first; how to read the efficiency numbers
Do not try to maximize CPU or memory efficiency. Billing is whole machine x duration, so spend goes where the machine-hours are. In a full run the top 14 steps were about 80% of cost and the 46 steps under 1% each together only about 5%. A tiny, fast task with 5% CPU and 2% memory use costs cents:
leave it on the smallest shape. Procedure: (1) `scripts/cost_by_process.py` sorted by cost; (2) look at the efficiency columns only for rows above about 1% of cost; (3) test the
candidates (single-process harness in SKILL.md, or one full run).
Reading the columns (Nextflow's own efficiency report compares with the REQUEST, which caps nothing; use the VM instead):
- `cpu` = median average CPU use / the VM's vCPUs. Low can mean idle threads or a serial phase, and fewer CPUs may not fix a serial phase; scaling must be measured.
- `rss` = peak RSS / the VM's RAM. A Java tool fills its heap (80% of the request), so high only means the heap was big; LOW is the trustworthy signal (e.g. GATK4_APPLYBQSR peaked at 0.5 GB on an 8 GB VM).
- 100% is not reachable: shapes come in fixed steps (2, 4, 8, 16 CPUs at 1, 4 or 8 GB per CPU).
- `idle` = dollars lost because the machine type is bigger than the request: that, not efficiency, is the direct cost of an ill-fitting request.
- `%cpu` in full-run traces looks sane; a single harness task can show an implausible value (1555% on 4 vCPUs).

## Machine type per task without the Batch jobs
- Nextflow `trace.fields` cannot carry machineType, priceModel or cost (only requested cpus, memory, disk, queue, accelerator).
- Seqera records them: `tw -o json runs view -w McCarrollLab/bican-um1_RNAseq -i <runId> task -t <taskId> --resources-requested`
  (machineType, priceModel, cloudZone, cpus, memory, disk). One call per task; works after the Batch jobs are gone.
- Batch jobs are named `nf-<hash>-<timestamp>`.

## Fusion and output upload (applies to every process)
- The time between the script ending and the task completing is Fusion uploading the OUTPUT (see "Why the disk matters" in SKILL.md), not spill. A tool that writes its output in one
  burst under a temporary name and renames it leaves a bigger tail than one that writes steadily, because the upload cannot start until the file exists.
- Java tools: `-m` / heap is a fraction (80%) of the request; RSS can exceed a tool's own memory budget (pipeline queues, buffers), so check peak RSS against the VM, not the budget.

## Candidate ideas that are policy decisions, not measurements
- Spot VMs are the largest cost lever but change failure behaviour (preempted long tasks rerun); Nextflow has no per-process spot directive (only the global `google.batch.spot`;
  a per-process route is `machineType = 'template://<spot template>'`). Decide with the user before testing.
- Dropping or fusing steps and making a validation step optional are pipeline-design changes: propose them to the user, do not tune them.

## Re-running the analysis
Inputs: the full run's `pipeline_info/execution_trace_*.txt` (written only when the run ends; otherwise take per-task rows from Seqera).
1. Download the trace: `gcloud storage cp gs://.../pipeline_info/execution_trace_*.txt trace.txt`
2. One job per process:
   `awk -F'\t' 'NR>1 && $3!="-" && $5=="COMPLETED"{split($4,a," \\(");n=split(a[1],b,":");p=b[n]; if(!(p in s)){s[p]=1; split($3,j,"/"); print p, j[1]}}' trace.txt > jobs.txt`
3. Machine types:
   `cat jobs.txt | xargs -P 12 -n 2 sh -c 'echo "$0 $(gcloud batch jobs describe $1 --location us-central1 --project bican-um1-mccarroll --format="value(status.taskGroups.group0.instances[0].machineType,taskGroups[0].taskSpec.computeResource.cpuMilli,taskGroups[0].taskSpec.computeResource.memoryMib)" | tr "\t" " ")"' > machines.txt`
4. `python3 -I scripts/cost_by_process.py trace.txt machines.txt` prints per process: tasks, machine, hours, cost, share, `idle` (cost of machine rounding),
   median %cpu, peak RSS. Sorted by cost: tune the top rows first, and rows with high `idle` or low RSS relative to the machine first of all.
Use the same method on a baseline and a candidate run to compare them.
