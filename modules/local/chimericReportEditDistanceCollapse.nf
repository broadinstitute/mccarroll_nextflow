process CHIMERIC_REPORT_EDIT_DISTANCE_COLLAPSE {
    tag "${meta.id}"
    label 'process_low'
    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    tuple val(meta), path(selectedCells)
    path chimericTranscripts

    output:
    tuple val(meta), path("${output_file}"), emit: molBc
    tuple val("${task.process}"), val('ChimericReportEditDistanceCollapse'), eval("ChimericReportEditDistanceCollapse --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_ChimericReportEditDistanceCollapse

    script:
    output_file = meta.id + ".molBC.txt.gz"
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    ChimericReportEditDistanceCollapse \
        -m ${javaMemMb}m \
        --INPUT ${chimericTranscripts} \
        --OUTPUT ${output_file} \
        --CELL_BC_FILE ${selectedCells} \
        --IGNORE_CHIMERIC true \
        --NUM_THREADS ${task.cpus} \
        ${task.ext.libdeflateArgs ?: ''}
    """
}
