include { locusFunctionClpArguments } from '../../modules/local/locusFunction.nf'
include { replaceExtension          } from '../../modules/local/FileUtil.nf'

process MARK_CHIMERIC_READS {
    tag "${meta.id}"
    label 'process_low'

    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    tuple val(meta), path(inputBam)
    val strandStrategy
    val locusFunction
    val createIndex

    output:
    tuple val(meta), path("${output_file}"), emit: chimericMarkedBam
    tuple val(meta), path("${output_index}"), emit: bai, optional: true
    tuple val(meta), path("${output_metrics}"), emit: chimericReadMetrics
    tuple val(meta), path("${output_chimeric_transcripts}"), emit: chimericTranscripts
    tuple val("${task.process}"), val('MarkChimericReads'), eval("MarkChimericReads --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_MarkChimericReads

    script:
    output_file = meta.id + ".chimeric_marked.bam"
    if (createIndex) {
        output_index = replaceExtension(output_file, "bam", "bai")
    }
    else {
        output_index = []
    }
    output_metrics = meta.id + ".chimeric_read_metrics"
    output_chimeric_transcripts = meta.id + ".chimeric_transcripts.txt.gz"
    locusFunctionArgs = locusFunctionClpArguments(locusFunction)
    def javaMemMb = (task.memory.toMega() * 0.8) as int
    """
    MarkChimericReads \
          -m ${javaMemMb}m \
          --I ${inputBam} \
          --O ${output_file} \
          --METRICS ${output_metrics} \
          --OUTPUT_REPORT ${output_chimeric_transcripts} \
          --STRAND_STRATEGY ${strandStrategy} \
          ${locusFunctionArgs} \
          --COMPRESSION_LEVEL ${task.ext.compressionLevel ?: 0} \
          --WRITER_THREADS ${task.ext.writerThreads ?: 1} \
          --CREATE_INDEX ${createIndex} \
          --VALIDATION_STRINGENCY SILENT \
          --NUM_THREADS ${task.cpus} \
          ${task.ext.libdeflateArgs ?: ''}
    """
}
