process MAKE_TRIPLET_DGE {
    tag "${meta.id}"
    label 'process_low'
    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    tuple val(meta), path(denseDge)
    path reducedGtf

    output:
    tuple val(meta), path("${matrix}"), emit: matrix
    tuple val(meta), path("${features}"), emit: features
    tuple val(meta), path("${barcodes}"), emit: barcodes
    tuple val("${task.process}"), val('MakeTripletDge'), eval("MakeTripletDge --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_MakeTripletDge

    script:
    matrix = "matrix.mtx.gz"
    features = "features.tsv.gz"
    barcodes = "barcodes.tsv.gz"
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    MakeTripletDge \
        -m ${javaMemMb}m \
        --YAML "dges: [{dge: ${denseDge}}]" \
        --OUTPUT ${matrix} \
        --OUTPUT_FEATURES ${features} \
        --OUTPUT_CELLS ${barcodes} \
        --REDUCED_GTF ${reducedGtf} \
        ${task.ext.libdeflateArgs ?: ''}
    """
}
