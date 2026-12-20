process MERGE_RNA_SEQ_METRICS {
    tag "${library}"
    label 'process_low'
    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    val library
    path metrics

    output:
    path "${output_file}", emit: mergedRnaSeqMetrics
    tuple val("${task.process}"), val('MergeRnaSeqMetrics'), eval("MergeRnaSeqMetrics --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_MergeRnaSeqMetrics

    script:
    output_file = "${library}.fracIntronicExonic.txt"
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    MergeRnaSeqMetrics \
        -m ${javaMemMb}m \
        --INPUT ${metrics.join(' --INPUT ')} \
        --OUTPUT ${output_file} \
        ${task.ext.libdeflateArgs ?: ''}
    """
}
