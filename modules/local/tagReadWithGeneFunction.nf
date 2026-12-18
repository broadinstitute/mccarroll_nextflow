process TAG_READ_WITH_GENE_FUNCTION {
    tag "${meta.id}"
    label 'process_low'

    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    tuple val(meta), path(inputBam)
    path gtf

    output:
    tuple val(meta), path("${output_file}"), emit: taggedBam
    tuple val("${task.process}"), val('TagReadWithGeneFunction'), eval("TagReadWithGeneFunction --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_TagReadWithGeneFunction

    script:
    output_file = meta.id + ".mapped_tagged.bam"
    def javaMemMb = (task.memory.toMega() * (task.ext.heapFraction ?: 0.8)) as int
    """
    TagReadWithGeneFunction \
          -m ${javaMemMb}m \
          --I ${inputBam} \
          --O ${output_file} \
          --ANNOTATIONS_FILE ${gtf} \
          --COMPRESSION_LEVEL ${task.ext.compressionLevel ?: 0} \
          --WRITER_THREADS ${task.ext.writerThreads ?: 1} \
          --VALIDATION_STRINGENCY SILENT \
          --NUM_THREADS ${task.cpus} \
          ${task.ext.libdeflateArgs ?: ''}
    """
}
