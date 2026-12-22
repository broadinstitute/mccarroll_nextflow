# conf/google: notes for resources.config

`resources.config` holds the lab's Google Batch settings (machine type, per-process CPUs and memory, retries). This file holds the reasons and the status of
experiments, so the config can stay terse. Run-by-run measurements and decisions are in the tuning log kept by whoever runs the tuning (see
`.claude/skills/google-batch-vm-tuning/`, which also has the scripts to cost and compare runs).

## How a request becomes a VM

Google Batch rounds a request up to a predefined machine type and bills the WHOLE machine for the task `duration` (VM start, the tool, and the Fusion upload
after it). Wildcard machine types are silently ignored when `NXF_CLOUDINFO_ENABLED=false`, as in our compute environments, so the `machineType` closure picks an
exact machine: the smallest size in `[2, 4, 8, 16, 32, 48, 64, 80, 96, 128]` with enough CPUs and memory, `highcpu` if GB <= CPUs (1 GB/vCPU), `standard` if
GB <= 4 x CPUs, otherwise `highmem` (8 GB/vCPU). Examples: 4 CPU / 16 GB is n2-standard-4; 2 CPU / 2 GB is n2-highcpu-2; 8 CPU / 30 GB is n2-standard-8.
Machine-family profiles (add to the Google profile): `mccarroll_nxf_google_n2` (explicit name for the default, exact N2 machines), `mccarroll_nxf_google_e2`, `mccarroll_nxf_google_n4`, `mccarroll_nxf_google_auto`. `mccarroll_nxf_google_n4` runs everything on N4 (Hyperdisk only, max 80 CPUs, highcpu is 2 GB/CPU) except CellBender: it replaces the workspace config's pd-balanced scratch disk with hyperdisk-balanced (Nextflow sets the Hyperdisk boot disk itself); EXPERIMENTAL. Add the profile `mccarroll_nxf_google_e2` (`--profile mccarroll_nxf_google_e2` in the CLP) to run everything on E2 (benchmarking), except CellBender, or `mccarroll_nxf_google_auto` to request no machine type at all and let Google Batch choose the VM from each task's CPUs and memory (the pinned E2 steps below are also left to Batch). The request only selects the VM; there is no per-task memory cap. The disk
setting is deliberately not touched (the workspace config written by `configure_tw_workspace.sh` sets a 100 GB pd-balanced scratch disk, and `/tmp` is that disk).

CPUs are not scaled by retries: a retry raises memory only. Java programs use `ext.heapFraction` (default 0.8, set in `resources.config`; override per program with `withName`) of the request as their heap.

## Retries

Retries come from the Seqera compute environment (`configure_tw_workspace.sh` in dropseqrna): exit codes 130-145, 104, 173-177 and 50001-50006, up to 3
retries, otherwise `finish`. This config sets no retry strategy of its own, except `maxRetries = 1` on the E2 block. Since most memory settings are
`N.GB * task.attempt`, a repeat failure also grows memory (up to 4x).

## Experimental settings (vm_right_sizing run 2, 2026-12-12)

These are trials, not recommendations. Keep or revert each according to the results in the tuning log.

- **2 CPU / 2 GB (n2-highcpu-2), memory 2 -> 4 -> 8 GB on retry:** `MERGE_SPLIT_DGES` and `GATK4_APPLYBQSR` (peak RSS 0.5 GB on an 8 GB VM in run 1, 11% of run cost).
  A 2 GB VM is tight for a 1.6 GB heap, so some retries are expected; a retry at 4 GB lands on an n2-standard-2.
- **n2-highcpu-4, 4 CPU / 4 GB:** `MERGE_UMI_READ_INTERVALS` (streaming, threaded merge: Drop-seq #636, #637, dropseqrna #2925; peak 0.7 GB; 2.2x faster and 14% cheaper than highcpu-2).
- **n2-standard-2, 2 CPU / 8 GB, heap 70% (since 2026-12-20):** `MERGE_MOLECULAR_BARCODE_DISTRIBUTION_BY_GENE` and `MERGE_GATHER_DIGITAL_ALLELE_FREQUENCIES`. Each failed once
  (Batch 50002) on 2 GB in the 2G and 4G batch-size runs.
- **4 CPUs, measured in run 2 (vs 2 CPUs in run 1, same memory).** An n2-standard-4 costs about 1.8x (8 GB steps) or 1.4x (16 GB steps) the 2-CPU VM per hour, so 4 CPUs
  pay only if the task time falls by more than that. Kept: `SINGLE_CELL_RNA_SEQ_METRICS_COLLECTOR` (38 -> 24 min) and `TAG_READ_WITH_GENE_FUNCTION` (59 -> 38 min), both 16 GB,
  cheaper per task; `SAMTOOLS_IMPORT` (29 -> 17 min, 8 GB, +11% cost; kept because it is rate-limiting). Kept for now while their code is optimized, all on the critical
  path: `MARK_CHIMERIC_READS` (79 -> 52 min, +22%), `DISCOVER_META_GENES` and `CREATE_META_GENE_BAM` (25 -> 17-18 min, +28%). Reverted to 2 CPUs (no speedup or off the
  critical path): `CORRECT_SCRNA_READ_PAIRS` (51 -> 50 min), `DIGITAL_EXPRESSION` (21 -> 21 min), `GATHER_UMI_READ_INTERVALS` (27 -> 20 min, 90 min of slack).
- `GATK4_MERGEBAMALIGNMENT`, `PICARD_SORTSAM`, `SELECT_CELLS_BY_NUM_TRANSCRIPTS`: 8 GB heap sizing still to be verified (the Java heap fills whatever it is given, so
  peak RSS does not show the need). A task that runs out is killed and retried at 16 GB. The first two are kept for switching back from `FGUMI_ZIPPER`.

## Level-2 BAMs with parallel writers (run 4 baseline)

Drop-seq #640 added `--WRITER_THREADS` (parallel BAM compression). With 4 writer threads, level 2 takes about the same wall time as level 0 and the BAM is about 8x
smaller (MarkChimericReads benchmark in the PR). `conf/google.config` sets `bamCompressionLevel = 2` (default 0 elsewhere) and `resources.config` sets
`ext.writerThreads = 4` for the five steps that write a BAM: `PREALIGNMENT_TAG_AND_TRIM` (only PolyATrimmer, the last program of the pipe; the piped programs stay at level 0),
`CORRECT_SCRNA_READ_PAIRS`, `TAG_READ_WITH_GENE_FUNCTION`, `MARK_CHIMERIC_READS`, `CREATE_META_GENE_BAM`. `GATK4_APPLYBQSR` already writes level 2 through the gatk wrapper.
To give the writers CPUs, `CORRECT_SCRNA_READ_PAIRS` (was 2 CPU / 8 GB) and `MARK_CHIMERIC_READS` / `CREATE_META_GENE_BAM` (were 4 CPU / 8 GB) moved to n2-standard-4.
`MARK_CHIMERIC_READS` with `--CREATE_INDEX true` (runBqsr false) falls back to the single-threaded writer. This run is the baseline; per-step tuning follows. Requires a
`drop-seq_java` image that includes #640.

## Why the other settings are what they are

- **`SPLIT_BAM_BY_CELL` 8 CPUs, `PREALIGNMENT_TAG_AND_TRIM` 8 CPUs:** with 4 CPUs they ran 1.84x and 1.5x slower in run 1
  for no cost saving. `SPLIT_BAM_BY_CELL` needs 16 GB for most data sets (`--NUM_THREADS` is the CPU count) and replaces the size-based formula in `modules.config`. Cloud replicas (run 2 follow-up) showed 4/4, 2/6 and 8/8 reader/writer threads finish in 101, 107 and 101 min, so the default `--NUM_THREADS 8` (4 readers, 4 writers) is validated; the calling thread is the limit.
  `PREALIGNMENT_TAG_AND_TRIM` sizes its own memory in the module (about 29 GB, mostly a 20 GB reserve for its four piped programs; the whole task peaked at 7.5 GiB);
  with 8 CPUs that selects n2-standard-8.
- **`ASSIGN_CELLS_TO_SAMPLES` 4 CPU / 16 GB (n2-standard-4):** cores used stay near 2.2 of 4 (2.7 of 8 on 8 CPUs), so the step is not CPU-bound. Replicas of one shard: 8 CPUs 42.9 min, 4 CPUs 56.3 min,
  4 CPUs with `--NUM_THREADS 8` 53.5 min; the 4-CPU step costs about 31% less (about $1.1 per run) and adds about 13 min to a step with about 5 min of slack. Further speedup needs code work (single VCF writer, unthreaded computation).
- **`DETECT_DOUBLETS`, `GATHER_DIGITAL_ALLELE_COUNTS` 4 CPUs:** 8 CPUs would cost 65-80% more per task for 4-7 minutes saved.
- **`STAR_ALIGN` 8 CPU / 32 GB (n2-standard-8), retry on n2-highmem-8 / 64 GB:** peak RSS about 29-30 GiB, and STAR plateaus near 8.5 cores, so 16 CPUs add nothing but cost. Replicas
  of one shard (same disk and inputs): 16 CPU 18.3 min, 8 CPU / 32 GB 28.0 min, 8 CPU / 64 GB 27.3 min; the 8 CPU / 32 GB step costs about 24% less (about $0.7 per run) and adds about 10 min to a
  critical-path step. The 32 GB request leaves little headroom, so an out-of-memory failure retries with 64 GB (memory scales with attempt). `conf/star_single_thread.config` is
  included after this file, so `--forceStarSingleThread` still wins.
- **`PREFILTER_VCF` 8 CPU / 8 GB (n2-highcpu-8):** little memory (peak 3.3 GiB reading the BCF) but many threads (`--NUM_THREADS` is the CPU count).
- **`CALL_STAMPS_SVM_NUCLEI` 36 GB:** peaked at 29.4 GiB, too close to the 31 GiB of an n2-highmem-4, so it asks for an n2-highmem-8.
- **E2 for short, single-threaded tools (e2-standard-2, 2 CPU / 8 GB; 2 CPUs; one retry on e2-highmem-2 / 16 GB):** `CREATE_METACELLS`, `MAKE_TRIPLET_DGE`, `VALIDATE_ALIGNED_SAM` and the
  `MERGE_*` reporters (barcode correction, cell-to-sample, chimeric read, DGE summaries, doublet, filtered read, meta gene, read quality, RNA-seq, single-cell RNA-seq metrics).
  Their Drop-seq tools have no thread option; in run compression_2 every task took under 5 min of tool time and peaked under 1 GB. E2 is about 30% cheaper per hour than
  n2-standard-2 (saves about $0.03 per run: prices to be re-checked); the names are exact because wildcards are ignored. TO BE VERIFIED: first run's tool times and any retries.
- **Small steps (2 CPU / 8 GB or 16 GB, 4 CPU / 32 GB):** sized from the peak RSS and CPU of every task in the full-library baseline run (Seqera `2wkoJ7Qi1m6z0L`,
  12 shards): peaks under 3.5 GiB using about 1 CPU for the 8 GB group; 5-8.5 GiB for the 16 GB group; 15-26 GiB for the R/Python 32 GB group.

## Processes not in a block

- `CELLBENDER_REMOVEBACKGROUND`: `conf/google/cellbender.config` (n1 + T4).
- **`COUNT_BARCODE_SEQUENCES` 16 CPU / 16 GB (n2-highcpu-16):** the tool reads each input BAM whole on its own thread, so the module passes `--NUM_THREADS` = min(CPUs, number of inputs) (8 here). Peak memory 3.6 GiB. Test 12 (8 level-2 BAMs): n2-highmem-2 baseline 92 min / $0.23; n2-highcpu-8 24 min / $0.12; n2-highcpu-16 17 min / $0.17. The 16-CPU shape was chosen because the step is on the critical path (1.41x faster than 8 CPUs for +38% cost); the 8 counting threads leave Fusion and the JVM room on 16 vCPUs.
- `CHECK_BARCODE_ACCEPTANCE_RATE`, `SEND_EMAIL`, `WRITE_PROPERTIES`: local executor, so they run in the Nextflow head node (7.8 GB available), not on a VM.
  Never give them more memory than the head node has (a block with 8 GB failed the first run launch).
- `PICARD_FASTQTOSAM`, `PICARD_COLLECTRNASEQMETRICS`: not used by any workflow.
