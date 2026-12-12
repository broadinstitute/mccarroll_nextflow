# conf/google: notes for resources.config

`resources.config` holds the lab's Google Batch settings (machine type, per-process CPUs and memory, retries). This file holds the reasons and the status of
experiments, so the config can stay terse. Run-by-run measurements and decisions are in the tuning log kept by whoever runs the tuning (see
`.claude/skills/google-batch-vm-tuning/`, which also has the scripts to cost and compare runs).

## How a request becomes a VM

Google Batch rounds a request up to a predefined machine type and bills the WHOLE machine for the task `duration` (VM start, the tool, and the Fusion upload
after it). Wildcard machine types are silently ignored when `NXF_CLOUDINFO_ENABLED=false`, as in our compute environments, so the `machineType` closure picks an
exact machine: the smallest size in `[2, 4, 8, 16, 32, 48, 64, 80, 96, 128]` with enough CPUs and memory, `highcpu` if GB <= CPUs (1 GB/vCPU), `standard` if
GB <= 4 x CPUs, otherwise `highmem` (8 GB/vCPU). Examples: 4 CPU / 16 GB is n2-standard-4; 2 CPU / 2 GB is n2-highcpu-2; 8 CPU / 30 GB is n2-standard-8.
Set `MCCARROLL_NXF_MACHINE_FAMILY=e2` to run everything on E2 (benchmarking). The request only selects the VM; there is no per-task memory cap. The disk
setting is deliberately not touched (the Seqera compute environment sets a 100 GB pd-balanced scratch disk, and `/tmp` is that disk).

CPUs are not scaled by retries: a retry raises memory only. Java programs use 80% of the request as their heap.

## Retries

On top of the `base.config` list (130-145, which includes 137, the exit of a Java out-of-memory because the containers set
`-XX:OnOutOfMemoryError='kill -9 %p'`; 104 connection reset; 175-177 Fusion snapshots) these runs also retry:
173 (Fusion could not reach storage before the task started; temporary), 174 (Fusion I/O error, or its upload of the outputs failed), and
50002 (Batch lost contact with the VM; seen once, and the retry succeeded). 172 (a bucket, permission or quota problem) is not retried, because it fails
the same way every time. Anything else finishes the in-flight tasks and stops (`finish`). Two retries; since most memory settings are `N.GB * task.attempt`,
a repeat failure also grows memory (up to 3x).

## Experimental settings (vm_right_sizing run 2, 2026-12-12)

These are trials, not recommendations. Keep or revert each according to the results in the tuning log.

- **2 CPU / 2 GB (n2-highcpu-2), memory 2 -> 4 -> 8 GB on retry:** `MERGE_MOLECULAR_BARCODE_DISTRIBUTION_BY_GENE`, `MERGE_SPLIT_DGES`,
  `MERGE_GATHER_DIGITAL_ALLELE_FREQUENCIES`, `MERGE_UMI_READ_INTERVALS` (rewritten as streaming, threaded merges: Drop-seq #636 and #637,
  dropseqrna #2925, whose PRs recommend about 2 CPUs / 2 GB and say a 1 GB heap works; the modules pass `--NUM_THREADS`), and `GATK4_APPLYBQSR` (peak RSS 0.5 GB
  on an 8 GB VM in run 1, 11% of run cost). A 2 GB VM is tight for a 1.6 GB heap, so some retries are expected; a retry at 4 GB lands on an n2-standard-2.
- **4 CPUs to measure thread scaling:** `CORRECT_SCRNA_READ_PAIRS`, `CREATE_META_GENE_BAM`, `DIGITAL_EXPRESSION`, `DISCOVER_META_GENES`, `GATHER_UMI_READ_INTERVALS`,
  `MARK_CHIMERIC_READS`, `SAMTOOLS_IMPORT` (8 GB) and `SINGLE_CELL_RNA_SEQ_METRICS_COLLECTOR`, `TAG_READ_WITH_GENE_FUNCTION` (16 GB). All ran on 2 CPUs in run 1
  with the same memory, so CPU count is the only variable. An n2-standard-4 costs about 1.8x (8 GB steps) or 1.4x (16 GB steps) the run 1 VM per hour, so 4 CPUs
  pay only if the task time falls by more than that. Revert to 2 CPUs where they do not. `SAMTOOLS_IMPORT` is expected not to pay (a local benchmark found
  2 threads fastest; see issue #147).
- `GATK4_MERGEBAMALIGNMENT`, `PICARD_SORTSAM`, `SELECT_CELLS_BY_NUM_TRANSCRIPTS`: 8 GB heap sizing still to be verified (the Java heap fills whatever it is given, so
  peak RSS does not show the need). A task that runs out is killed and retried at 16 GB. The first two are kept for switching back from `FGUMI_ZIPPER`.

## Why the other settings are what they are

- **`ASSIGN_CELLS_TO_SAMPLES` 8 CPUs, `SPLIT_BAM_BY_CELL` 8 CPUs, `PREALIGNMENT_TAG_AND_TRIM` 8 CPUs:** with 4 CPUs they ran 1.33x, 1.84x and 1.5x slower in run 1
  for no cost saving. `SPLIT_BAM_BY_CELL` needs 16 GB for most data sets (`--NUM_THREADS` is the CPU count) and replaces the size-based formula in `modules.config`.
  `PREALIGNMENT_TAG_AND_TRIM` sizes its own memory in the module (about 29 GB, mostly a 20 GB reserve for its four piped programs; the whole task peaked at 7.5 GiB);
  with 8 CPUs that selects n2-standard-8.
- **`DETECT_DOUBLETS`, `GATHER_DIGITAL_ALLELE_COUNTS` 4 CPUs:** 8 CPUs would cost 65-80% more per task for 4-7 minutes saved.
- **`STAR_ALIGN` 16 CPU / 64 GB (n2-standard-16):** peak RSS about 30 GiB, and it uses about 8.5 cores at 12 or 16 threads, so the extra threads add nothing; the saving
  over the old 12 CPU / 72 GB request (n2-highmem-16) is the cheaper machine. A later trial: 8 CPU / 64 GB (n2-highmem-8). `conf/star_single_thread.config` is
  included after this file, so `--forceStarSingleThread` still wins.
- **`PREFILTER_VCF` 8 CPU / 8 GB (n2-highcpu-8):** little memory (peak 3.3 GiB reading the BCF) but many threads (`--NUM_THREADS` is the CPU count).
- **`CALL_STAMPS_SVM_NUCLEI` 36 GB:** peaked at 29.4 GiB, too close to the 31 GiB of an n2-highmem-4, so it asks for an n2-highmem-8.
- **Small steps (2 CPU / 8 GB or 16 GB, 4 CPU / 32 GB):** sized from the peak RSS and CPU of every task in the full-library baseline run (Seqera `2wkoJ7Qi1m6z0L`,
  12 shards): peaks under 3.5 GiB using about 1 CPU for the 8 GB group; 5-8.5 GiB for the 16 GB group; 15-26 GiB for the R/Python 32 GB group.

## Processes not in a block

- `CELLBENDER_REMOVEBACKGROUND`: `conf/google/cellbender.config` (n1 + T4).
- `COUNT_BARCODE_SEQUENCES`: 2 CPUs from `process_low`; memory sized from the allow list in `conf/modules.config`.
- `CHECK_BARCODE_ACCEPTANCE_RATE`, `SEND_EMAIL`, `WRITE_PROPERTIES`: local executor, so they run in the Nextflow head node (7.8 GB available), not on a VM.
  Never give them more memory than the head node has (a block with 8 GB failed the first run launch).
- `PICARD_FASTQTOSAM`, `PICARD_COLLECTRNASEQMETRICS`: not used by any workflow.
