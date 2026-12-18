process MERGE_SPLIT_DGES {
    tag "${library}"
    label 'process_low'
    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    val library
    path dges

    output:
    path "${output_file}", emit: dge
    tuple val("${task.process}"), val('MergeSplitDges'), eval("MergeSplitDges --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_MergeSplitDges

    script:
    output_file = "${library}.digital_expression.txt.gz"
    // --HEADER_STRINGENCY NONE because rules that each #LIBRARY in header has a prefix, and a unique UEI, are violated.
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    MergeSplitDges \
        -m ${javaMemMb}m \
        --INPUT ${dges.join(' --INPUT ')} \
        --OUTPUT ${output_file} \
      --NUM_THREADS ${task.cpus} \
      --OUTPUT_HEADER true \
      --HEADER_STRINGENCY NONE \
      ${task.ext.libdeflateArgs ?: ''}
    """
}
