#!/bin/bash
# Usage: run_host_test.sh --star_bam gs://... --unmapped gs://... [--hosts n2-standard-8:8:32,...]   dry run (-preview), launches nothing
#        run_host_test.sh --launch ...                                                              run on Google Batch
# Run from a COPY of this directory outside the repo's tracked files if you want the trace and .nextflow.log kept per experiment.
MODE="-preview"; if [ "$1" == "--launch" ]; then MODE=""; shift; fi
export NXF_CLOUDINFO_ENABLED=false
cd "$(dirname "$0")"
nextflow run host_test.nf -c host_test.config $MODE "$@"
