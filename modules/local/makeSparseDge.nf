process MAKE_SPARSE_DGE {
    tag "${meta.id}"
    label 'process_medium'
    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    tuple val(meta), path(denseDge)

    output:
    tuple val(meta), path("${matrix}"), emit: matrix
    tuple val(meta), path("${features}"), emit: features
    tuple val(meta), path("${barcodes}"), emit: barcodes
    tuple val("${task.process}"), val('MakeSparseDge'), eval("MergeDge --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_MakeSparseDge

    script:
    matrix = "matrix.mtx.gz"
    features = "features.tsv.gz"
    barcodes = "barcodes.tsv.gz"
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int

    """
    MergeDge \
        -m ${javaMemMb}m \
        --INPUT ${denseDge} \
        --OUTPUT ${matrix} \
        --OUTPUT_FORMAT MM_SPARSE_10X \
        --OUTPUT_HEADER false \
        --OUTPUT_FEATURES ${features} \
        --OUTPUT_CELLS ${barcodes} \
        --NUM_THREADS ${task.cpus} \
        ${task.ext.libdeflateArgs ?: ''}
    """
}
