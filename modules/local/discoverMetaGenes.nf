include { locusFunctionClpArguments } from '../../modules/local/locusFunction.nf'

process DISCOVER_META_GENES {
    tag "${meta.id}"
    label 'process_low'

    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    tuple val(meta), path(bam)
    path selectedCells
    val locusFunction
    val functionalStrategy

    output:
    tuple val(meta), path("${output_report}"), emit: metaGeneReport
    tuple val("${task.process}"), val('DiscoverMetaGenes'), eval("DiscoverMetaGenes --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_DiscoverMetaGenes

    script:
    output_report = "${meta.id}.metagene_report.txt"
    locusFunctionArgs = locusFunctionClpArguments(locusFunction)
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    DiscoverMetaGenes \
        -m ${javaMemMb}m \
        --INPUT ${bam} \
        --CELL_BC_FILE ${selectedCells} \
        --WRITE_SINGLE_GENES true \
        --FUNCTIONAL_STRATEGY ${functionalStrategy} \
        ${locusFunctionArgs} \
        --REPORT ${output_report} \
        --NUM_THREADS ${task.cpus} \
        --VALIDATION_STRINGENCY SILENT \
        ${task.ext.libdeflateArgs ?: ''}
    """
}
