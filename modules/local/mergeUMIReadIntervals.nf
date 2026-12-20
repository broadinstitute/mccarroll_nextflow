process MERGE_UMI_READ_INTERVALS {
    tag "${meta.id}"
    label 'process_low'
    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    // the perBamUMIReadIntervals have a less-complete meta, so pass it separately
    val meta
    path perBamUMIReadIntervals

    output:
    tuple val(meta), path("${output_file}"), emit: umiReadIntervals
    tuple val("${task.process}"), val('MergeUMIReadIntervals'), eval("MergeUMIReadIntervals --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_MergeUMIReadIntervals

    script:
    output_file = meta.id + ".umi_read_intervals.tsv.gz"
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    MergeUMIReadIntervals \
        -m ${javaMemMb}m \
        --INPUT ${perBamUMIReadIntervals.join(' --INPUT ')} \
        --OUTPUT ${output_file} \
        --NUM_THREADS ${task.cpus} \
        ${task.ext.libdeflateArgs ?: ''}
    """
}
