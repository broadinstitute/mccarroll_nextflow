process BAM_TAG_HISTOGRAM {
    tag "${meta.id}"
    label 'process_low'

    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    tuple val(meta), path(inputBam)
    val tag
    val extension

    output:
    tuple val(meta), path("${output_file}"), emit: histogram
    tuple val("${task.process}"), val('BamTagHistogram'), eval("BamTagHistogram --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_BamTagHistogram

    script:
    output_file = "${meta.id}.${extension}"
     def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
   """
    BamTagHistogram \
          -m ${javaMemMb}m \
          --I ${inputBam} \
          --OUTPUT ${output_file} \
          --TAG ${tag} \
          --FILTER_PCR_DUPLICATES false \
          --VALIDATION_STRINGENCY SILENT \
          --NUM_THREADS ${task.cpus} \
          ${task.ext.libdeflateArgs ?: ''}
    """
}
