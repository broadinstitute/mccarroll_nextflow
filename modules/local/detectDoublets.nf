include { locusFunctionClpArguments } from '../../modules/local/locusFunction.nf'

process DETECT_DOUBLETS {
    tag "${meta.id}"
    label 'process_medium'

    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    tuple val(meta), path(inputBam), path(vcf), path(vcfIndex), path(donorAssignments)
    path selectedCells
    path donorFile
    path cbrbCellSelectionReport
    path alleleFrequency
    val strandStrategy
    val functionalStrategy
    val locusFunction
    val nonAutosomes

    output:
    tuple val(meta), path("${output_file}"), emit: doublets
    tuple val("${task.process}"), val('DetectDoublets'), eval("DetectDoublets --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_DetectDoublets

    script:
    output_file = "${meta.id}.doublets.txt"
    locusFunctionArgs = locusFunctionClpArguments(locusFunction)
    nonAutosomesString = nonAutosomes ? nonAutosomes.collect { seq -> "--IGNORED_CHROMOSOMES ${seq}" }.join(' ') : ''
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
   """
    DetectDoublets -m ${javaMemMb}m \
        --INPUT_BAM ${inputBam} \
        --VCF ${vcf} \
        --CELL_BC_FILE ${selectedCells} \
        --SINGLE_DONOR_LIKELIHOOD_FILE ${donorAssignments} \
        --SAMPLE_FILE ${donorFile} \
        --OUTPUT ${output_file} \
        --NUM_THREADS ${task.cpus} \
        --FORCED_RATIO 0.8 \
        ${locusFunctionArgs} \
        --STRAND_STRATEGY ${strandStrategy} \
        --FUNCTIONAL_STRATEGY ${functionalStrategy} \
        ${nonAutosomesString} \
          --CELL_CONTAMINATION_ESTIMATE_FILE ${cbrbCellSelectionReport} \
          --ALLELE_FREQUENCY_ESTIMATE_FILE ${alleleFrequency} \
          --VALIDATION_STRINGENCY SILENT \
          ${task.ext.libdeflateArgs ?: ''}
    """
}
