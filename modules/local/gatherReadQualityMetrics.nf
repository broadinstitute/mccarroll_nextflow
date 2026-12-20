process GATHER_READ_QUALITY_METRICS {
    tag "${meta.id}"
    label 'process_low'
    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    tuple val(meta), path(bam)

    output:
    tuple val(meta), path("${output_file}"), emit: readQualityMetrics
    tuple val("${task.process}"), val('GatherReadQualityMetrics'), eval("GatherReadQualityMetrics --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_GatherReadQualityMetrics

    script:
    output_file = meta.bamBase + ".ReadQualityMetrics.txt"
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    GatherReadQualityMetrics \
        -m ${javaMemMb}m \
        --INPUT ${bam} \
        --OUTPUT ${output_file} \
        --NUM_THREADS ${task.cpus} \
        --VALIDATION_STRINGENCY SILENT \
        ${task.ext.libdeflateArgs ?: ''}
    """
}
