include { SAMTOOLS_IMPORT                  } from '../../modules/nf-core/samtools/import/main'
include { COUNT_BARCODE_SEQUENCES          } from '../../modules/local/countBarcodeSequences.nf'
include { CORRECT_SCRNA_READ_PAIRS         } from '../../modules/local/correctScrnaReadPairs.nf'
include { SPLIT_BAM_BY_CELL                } from '../../modules/local/splitBamByCell.nf'
include { collectInOrder ; getUserName } from '../../modules/local/workflowUtil.nf'
include { WRITE_PROPERTIES                 } from '../../modules/local/writeProperties.nf'
include { MERGE_BARCODE_CORRECTION_METRICS } from '../../modules/local/mergeBarcodeCorrectionMetrics.nf'
workflow tag_and_split_bam_workflow {
    take:
    fastq_read1
    fastq_read2
    rawBam
    library
    beadStructure
    allowedBarcodes

    main:
        workflowProperties = [
        submitter: getUserName(),
        library: library,
        experimentDate: params.experimentDate,
        version10X: params.version10X,
        beadStructure: beadStructure,
        allowedBarcodes: allowedBarcodes.toUriString(),
        fivePrimeAdapter: params.fivePrimeAdapter,
        cellBarcodeTag: params.cellBarcodeTag,
        sampleType: params.sampleType,
        stage: 'beginning'
        ]
    if (fastq_read1 != null && fastq_read1.size() > 0) {
        // Check that read1 and read2 lists have the same length
        if (fastq_read1.size() != fastq_read2.size()) {
            error(
                "The number of read1 and read2 files must be the same: " + "found ${fastq_read1.size()} read1 files and ${fastq_read2.size()} read2 files."
            )
        }
        workflowProperties.fastq_read1 = fastq_read1
        workflowProperties.fastq_read2 = fastq_read2
        fastqTuples = fastq_read1
            .withIndex()
            .collect { read1, idx ->
                def read2 = fastq_read2[idx]
                // funky BAM file naming convention, plus passing meta.library so closuer in modules.config can set RG values
                return [[id: library + "." + idx + ".raw", library: library, collectIndex: idx], [read1, read2]]
            }
        fastqChannel = channel.fromList(fastqTuples)
        // Import FASTQ files into BAM using SAMTOOLS_IMPORT - replaces PICARD_FASTQTOSAM
        SAMTOOLS_IMPORT(fastqChannel)
        localRawBam = SAMTOOLS_IMPORT.out.bam
    }
    else if (rawBam != null && rawBam.size() > 0) {
        workflowProperties.rawBam = rawBam
        bamTuples = rawBam
            .withIndex()
            .collect { bam, idx ->
                return [[id: library + "." + idx + ".raw", library: library, collectIndex: idx], bam]
            }
        localRawBam = channel.fromList(bamTuples)
    }
    else {
        error("Manifest must contain either 'fastq' or 'rawBam' key.")
    }
    WRITE_PROPERTIES(workflowProperties)
    // collect() because all the BAMs need to be processed together.
    collectedRawBams = collectInOrder(localRawBam)
    COUNT_BARCODE_SEQUENCES(
        beadStructure,
        library,
        collectedRawBams,
        allowedBarcodes,
    )
    CORRECT_SCRNA_READ_PAIRS(
        localRawBam,
        beadStructure,
        params.cellBarcodeTag,
        library,
        COUNT_BARCODE_SEQUENCES.out.barcodeCounts,
            [], // Default output BAM naming strategy
            true // Tag both reads
    )
    SPLIT_BAM_BY_CELL(
        library,
        collectInOrder(CORRECT_SCRNA_READ_PAIRS.out.correctedBam),
        params.targetBamSizeMBytes,
    )
    MERGE_BARCODE_CORRECTION_METRICS(
        library,
        collectInOrder(CORRECT_SCRNA_READ_PAIRS.out.correctedBarcodeMetrics),
    )

    // Because SPLIT_BAM_BY_CELL.out.splitBams is a glob, it produces a channel containing a single item which is a
    // list of all the split BAMs.  We want to flatten that so that the output channel contains one item per split BAM.
    splitBams = SPLIT_BAM_BY_CELL.out.splitBams.flatten()

    emit:
    rawBam                  = localRawBam
    barcodeCounts           = COUNT_BARCODE_SEQUENCES.out.barcodeCounts
    correctedBarcodeMetrics = MERGE_BARCODE_CORRECTION_METRICS.out.mergedMetrics
    cbcCorrectedBam         = CORRECT_SCRNA_READ_PAIRS.out.correctedBam
    splitBams               = splitBams
    splitBamReport          = SPLIT_BAM_BY_CELL.out.splitBamReport
    splitBamManifest        = SPLIT_BAM_BY_CELL.out.splitBamManifest
    bamList                 = SPLIT_BAM_BY_CELL.out.bamList
    properties              = WRITE_PROPERTIES.out
}
