include { locusFunctionClpArguments } from '../../modules/local/locusFunction.nf'

process PREFILTER_VCF {
    tag "${outputPrefix}"
    label 'process_medium'

    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    path vcf
    path annotationsFile
    path donorFile
    val locusFunction
    val nonAutosomes
    val outputPrefix

    output:
    path "${output_file}", emit: vcf
    path "${output_file}.idx", emit: vcfIndex
    tuple val("${task.process}"), val('PrefilterVcf'), eval("PrefilterVcf --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_PrefilterVcf

    script:
    output_file = "${outputPrefix}.prefiltered.bcf"
    locusFunctionArgs = locusFunctionClpArguments(locusFunction)
    nonAutosomesString = nonAutosomes ? nonAutosomes.collect { seq -> "--IGNORED_CHROMOSOMES ${seq}" }.join(' ') : ''
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    PrefilterVcf \
          -m ${javaMemMb}m \
          --VCF ${vcf} \
          --OUTPUT ${output_file} \
          --ANNOTATIONS_FILE ${annotationsFile} \
          --SAMPLE_FILE ${donorFile} \
          --SLIM_RECORDS true \
          ${locusFunctionArgs} \
          ${nonAutosomesString} \
          --VALIDATION_STRINGENCY SILENT \
          --NUM_THREADS ${task.cpus} \
          ${task.ext.libdeflateArgs ?: ''}
    """
}
