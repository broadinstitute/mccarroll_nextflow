---
name: fetch-compressed-bam
description: Get a large production BAM (BGZF level 0 intermediates, 100+ GB) onto local disk cheaply. Compresses it to level 5 on Google Batch with a one-process Nextflow workflow, downloads the small copy, and restores level 0 locally. Use when asked to pull a pipeline intermediate BAM (e.g. mapped_tagged.bam) for local tool benchmarking.
---

# Fetch a BAM through a compressed copy

Production intermediates are written at BGZF level 0 (a 127 GB BAM compresses to roughly a fifth at level 5). Compressing on a Batch VM next to the data means only the small file crosses the network.
Lossless: only the BGZF layer changes (`bgzip -dc | bgzip -l N`).

## Steps

1. **Find the real file.** A work-dir file of a downstream task may be a ~160 byte stub: read the task's `.fusion.symlinks` in its work dir, it names the upstream work dir that holds the real BAM.
   Work dir of a trace row: `gcloud batch jobs describe <native_id> --project=bican-um1-mccarroll --location=us-central1 --format=json` and look for `FUSION_WORK`. Confirm the size with `gcloud storage ls -l`.
2. **Check local disk first.** Free space must cover the level-0 size plus the compressed download (`df -h /downloads`). Ask before deleting anything to make room.
3. **Dry run, then launch** from a per-run COPY of `workflow/` (e.g. `~/vm_tuning_data/harness/compress_bam_<name>/`; `trace.txt` and `.nextflow.log` land in the launch directory):
   `./run_compress_bam.sh --bam gs://.../x.bam --outdir gs://bican-um1-mccarroll_temp/projects/bican-um1_RNAseq/<name>` (preview), then the same with `--launch`.
   Launch like the tuning harnesses: `NXF_ANSI_LOG=false nohup caffeinate -i ./run_compress_bam.sh --launch ... > run.log 2>&1 < /dev/null &`.
   Output: `<outdir>/<input basename>.l5.bam`. Use a `_temp` bucket.
4. **Download and restore level 0:** `gcloud storage cp` the file, then `bgzip -dc -@ 8 in.l5.bam | bgzip -l 0 -@ 8 > out.bam` (the local copy should look like the production file; local runs of Drop-seq tools need level-0 input to see the same read cost).
5. Delete the level-5 download afterwards if the space is needed. The bucket copy is in a `_temp` bucket.

## Lessons (why this is Nextflow and not a raw Batch job)

A hand-written Batch job JSON failed three times in one session: (1) `noExternalIpAddress: true` plus an explicit subnetwork: the VM agent never reported (18 minute timeout), the working pipeline jobs use neither;
(2) gcsfuse mount at `/mnt/in`: the default Container-Optimized OS image has a read-only root, mounts must be under `/mnt/disks/`; (3) gcsfuse does not create the output "directory" for a redirect: `mkdir -p` is needed.
Nextflow with Fusion has none of these: it uses the same compute environment as the pipeline (see `google-batch-vm-tuning/SKILL.md`, which also has the production scratch disk rule: `disk = 100 GB pd-balanced`).
Image: `community.wave.seqera.io/library/htslib_samtools_star_gawk:ae438e9a604351a4` (htslib `bgzip`).
