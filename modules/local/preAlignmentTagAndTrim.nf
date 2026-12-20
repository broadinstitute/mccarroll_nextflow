// Assume that standard 4GB heap is fine for all invocations except FilterBamByTag, because they don't load anything big into RAM.
def memoryForOtherProcesses() {
    def numOtherProcesses = 4
    return 5.GB * numOtherProcesses
}

process PREALIGNMENT_TAG_AND_TRIM {
    tag "${meta.id}"
      cpus  { 6     * task.attempt }
      memory { 8.GB * task.attempt + AllowListUtils.memoryForAllowList(allowedBarcodes) + memoryForOtherProcesses() }
      time  { 8.h   * task.attempt }

    container 'quay.io/broadinstitute/drop-seq_java:current'

    input:
    tuple val(meta), path(inputBam)
    val fivePrimeAdapter
    val beadStructure
    val cellularBarcodeTag
    val molecularBarcodeTag
    path allowedBarcodes
    val outputExtension

    output:
    tuple val(meta), path("${output_file}"), emit: taggedAndTrimmedBams
    tuple val(meta), path("${allow_list_metric_file}"), emit: allowListMetric
    // TODO: emit metrics
        tuple val("${task.process}"), val('TagBamWithReadSequenceExtended'), eval("TagBamWithReadSequenceExtended --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_TagBamWithReadSequenceExtended
        tuple val("${task.process}"), val('FilterBam'), eval("FilterBam --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_FilterBam
        tuple val("${task.process}"), val('FilterBamByTag'), eval("FilterBamByTag --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_FilterBamByTag
        tuple val("${task.process}"), val('TrimStartingSequence'), eval("TrimStartingSequence --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_TrimStartingSequence
        tuple val("${task.process}"), val('PolyATrimmer'), eval("PolyATrimmer --version 2>&1 | sed -n 's/.*Version://p'"), topic: versions, emit: versions_PolyATrimmer


    script:
    output_file = meta.id + "." + outputExtension
    allow_list_metric_file = "${output_file}.${cellularBarcodeTag}_bam_summary.txt"
    def parsedBeadStructure = new BeadStructure(beadStructure)
    def baseRange = parsedBeadStructure.getBaseRangeForElementType(BeadStructure.ElementType.Molecular)
    // Convert from zero-based to one-based indexing for Java command line argument
    def barcodedRead = parsedBeadStructure.getReadIndexForElementType(BeadStructure.ElementType.Molecular) + 1
    def templateRead = parsedBeadStructure.getReadIndexForElementType(BeadStructure.ElementType.Template) + 1
    def filterBamByTagJavaMemMb = (task.memory.toMega() - memoryForOtherProcesses().toMega()) * 0.8 as int

    """
    TagBamWithReadSequenceExtended \
          --I ${inputBam} \
          --O /dev/stdout \
          --SUMMARY ${output_file}.${molecularBarcodeTag}_bam_summary.txt \
          --BASE_RANGE ${baseRange} \
          --BASE_QUALITY 10 \
          --BARCODED_READ ${barcodedRead} \
          --DISCARD_READ true \
          --TAG_BOTH_READS false \
          --TAG_NAME ${molecularBarcodeTag} \
          --NUM_BASES_BELOW_QUALITY 1 \
          --COMPRESSION_LEVEL 0 \
          --VALIDATION_STRINGENCY SILENT \
          ${task.ext.libdeflateArgs ?: ''} | \
    FilterBam \
            --I /dev/stdin \
            --O /dev/stdout \
            --TAG_REJECT XQ \
            --PASSING_READ_THRESHOLD 0.1 \
          --COMPRESSION_LEVEL 0 \
          --VALIDATION_STRINGENCY SILENT \
          ${task.ext.libdeflateArgs ?: ''} | \
    FilterBamByTag \
        -m ${filterBamByTagJavaMemMb}m \
            --I /dev/stdin \
            --O /dev/stdout \
            --TAG_VALUES_FILE ${allowedBarcodes} \
            --TAG ${cellularBarcodeTag} \
            --ACCEPT_TAG true \
            --SUMMARY ${allow_list_metric_file} \
            --PASSING_READ_THRESHOLD 0 \
            --COMPRESSION_LEVEL 0 \
          --VALIDATION_STRINGENCY SILENT \
          ${task.ext.libdeflateArgs ?: ''} | \
    TrimStartingSequence \
            --I /dev/stdin \
            --O /dev/stdout \
          --OUTPUT_SUMMARY ${output_file}.adapter_trimming_report.txt \
          --SEQUENCE ${fivePrimeAdapter} \
          --MISMATCH_RATE 0.1 \
          --NUM_BASES 5 \
          --LENGTH_TAG Zl \
          --WHICH_READ ${templateRead} \
          --COMPRESSION_LEVEL 0 \
          --VALIDATION_STRINGENCY SILENT \
          ${task.ext.libdeflateArgs ?: ''} | \
          PolyATrimmer \
            --I /dev/stdin \
            --O ${output_file} \
          --OUTPUT_SUMMARY ${output_file}.polyA_trimming_report.txt \
          --MISMATCHES 0 \
          --NUM_BASES 6 \
          --LENGTH_TAG ZL \
          --ADAPTER_TAG ZA \
          --WHICH_READ ${templateRead} \
          --NEW true \
          --COMPRESSION_LEVEL ${task.ext.compressionLevel ?: 0} \
          --WRITER_THREADS ${task.ext.writerThreads ?: 1} \
          --VALIDATION_STRINGENCY SILENT \
          ${task.ext.libdeflateArgs ?: ''}
    """
}
