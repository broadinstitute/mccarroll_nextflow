process MERGE_MOLECULAR_BARCODE_DISTRIBUTION_BY_GENE {
    tag "${library}"
    label 'process_low'
    container 'us.gcr.io/mccarroll-scrna-seq/drop-seq_private_java:current'

    input:
    val library
    path chimericTranscripts

    output:
    path "${output_file}", emit: chimericTranscripts
    tuple val("${task.process}"), val('MergeMolecularBarcodeDistributionByGene'), eval("MergeMolecularBarcodeDistributionByGene --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_MergeMolecularBarcodeDistributionByGene

    script:
    output_file = library + ".chimeric_transcripts.txt.gz"
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    MergeMolecularBarcodeDistributionByGene \
        -m ${javaMemMb}m \
        --INPUT ${chimericTranscripts.join(' --INPUT ')} \
        --OUTPUT ${output_file} \
        --NUM_THREADS ${task.cpus} \
        --COLUMN_FLEXIBILTY  true \
        ${task.ext.libdeflateArgs ?: ''}
    """
}
