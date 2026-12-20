include { locusFunctionClpArguments } from '../../modules/local/locusFunction.nf'

process GATHER_DIGITAL_ALLELE_COUNTS {
    tag "${meta.id}"
    label 'process_medium'

    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    // Although the BAM doesn't have the most complete meta, it's used here because this is run on split BAMs so the output files need to be named appropriately.
    tuple val(meta), path(bam)
    path selectedCells
    path donorFile
    path bcf
    val locusFunction
    val strandStrategy
    val functionalStrategy
    val nonAutosomes
    val readMq

    output:
    tuple val(meta), path("${output_file}"), emit: digitalAlleleFrequencies
    tuple val("${task.process}"), val('GatherDigitalAlleleCounts'), eval("GatherDigitalAlleleCounts --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_GatherDigitalAlleleCounts

    script:
    output_file = "${meta.id}.allele_freq.txt"
    nonAutosomesString = nonAutosomes ? nonAutosomes.collect { seq -> "--IGNORED_CHROMOSOMES ${seq}" }.join(' ') : ''
    locusFunctionArgs = locusFunctionClpArguments(locusFunction)
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    GatherDigitalAlleleCounts \
          -m ${javaMemMb}m \
          --INPUT ${bam} \
          --VCF ${bcf} \
          --CELL_BC_FILE ${selectedCells} \
          --SAMPLE_FILE ${donorFile} \
          --ALLELE_FREQUENCY_OUTPUT ${output_file} \
          ${locusFunctionArgs} \
          --STRAND_STRATEGY ${strandStrategy} \
          --FUNCTIONAL_STRATEGY ${functionalStrategy} \
          ${nonAutosomesString} \
          --SINGLE_VARIANT_READS false \
          --MULTI_GENES_PER_READ false \
          --READ_MQ ${readMq} \
          --NUM_THREADS ${task.cpus} \
          --VALIDATION_STRINGENCY SILENT \
          ${task.ext.libdeflateArgs ?: ''}
    """
}
