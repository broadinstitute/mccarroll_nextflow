process MERGE_READ_QUALITY_METRICS {
    tag "${library}"
    label 'process_low'
    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    val library
    path metrics

    output:
    path "${output_file}", emit: mergedReadQualityMetrics
    tuple val("${task.process}"), val('MergeReadQualityMetrics'), eval("MergeReadQualityMetrics --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_MergeReadQualityMetrics

    script:
    output_file = "${library}.ReadQualityMetrics.txt"
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    MergeReadQualityMetrics \
        -m ${javaMemMb}m \
        --INPUT ${metrics.join(' --INPUT ')} \
        --OUTPUT ${output_file} \
        ${task.ext.libdeflateArgs ?: ''}
    """
}
