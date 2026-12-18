process MERGE_BAM_TAG_HISTOGRAMS {
    tag "${library}"
    label 'process_low'
    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    val library
    path metrics
    val extension

    output:
    path "${output_file}", emit: mergedBamTagHistograms
    tuple val("${task.process}"), val('MergeBamTagHistograms'), eval("MergeBamTagHistograms --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_MergeBamTagHistograms

    script:
    output_file = "${library}.${extension}"
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    MergeBamTagHistograms \
        -m ${javaMemMb}m \
        --INPUT ${metrics.join(' --INPUT ')} \
        --OUTPUT ${output_file} \
        ${task.ext.libdeflateArgs ?: ''}
    """
}
