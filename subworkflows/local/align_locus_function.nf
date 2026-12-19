include { PREALIGNMENT_TAG_AND_TRIM                    } from '../../modules/local/preAlignmentTagAndTrim.nf'
include { STAR_ALIGN                                   } from '../../modules/nf-core/star/align/main'
include { FGUMI_ZIPPER                                 } from '../../modules/local/fgumiZipper.nf'
// Java alternative to FGUMI_ZIPPER (see #163): re-enable these two includes and the commented block below.
// include { PICARD_SORTSAM                               } from '../../modules/nf-core/picard/sortsam/main'
// include { GATK4_MERGEBAMALIGNMENT                      } from '../../modules/nf-core/gatk4/mergebamalignment/main'
include { GATK4_BASERECALIBRATOR                       } from '../../modules/nf-core/gatk4/baserecalibrator/main'
include { GATK4_GATHERBQSRREPORTS                      } from '../../modules/nf-core/gatk4/gatherbqsrreports/main'
include { GATK4_APPLYBQSR                              } from '../../modules/nf-core/gatk4/applybqsr/main'
include { loadMtSequences ; shouldRunBqsr                  } from '../../modules/local/ReferenceMetadataLocator.nf'
include { TAG_READ_WITH_GENE_FUNCTION                  } from '../../modules/local/tagReadWithGeneFunction.nf'
include { MARK_CHIMERIC_READS                          } from '../../modules/local/markChimericReads.nf'
include { VALIDATE_ALIGNED_SAM                         } from '../../modules/local/validateAlignedSam.nf'
include { VALIDATE_SAM_FILE                            } from '../../modules/local/validateSamFile.nf'
include { SELECT_CELLS_BY_NUM_TRANSCRIPTS              } from '../../modules/local/selectCellsByNumTranscripts.nf'
include { DIGITAL_EXPRESSION                           } from '../../modules/local/digitalExpression.nf'
include { SINGLE_CELL_RNA_SEQ_METRICS_COLLECTOR        } from '../../modules/local/singleCellRnaSeqMetricsCollector.nf'
include { MERGE_CELLS_BY_NUM_TRANSCRIPTS               } from '../../modules/local/mergeCellsByNumTranscripts.nf'
include { MERGE_DGE_SUMMARIES                          } from '../../modules/local/mergeDgeSummaries.nf'
include { collectInOrder ; addMeta ; getUserName } from '../../modules/local/workflowUtil.nf'
include { MERGE_SPLIT_DGES                             } from '../../modules/local/mergeSplitDges.nf'
include { MERGE_SINGLE_CELL_RNA_SEQ_METRICS            } from '../../modules/local/mergeSingleCellRnaSeqMetrics.nf'
include { MAKE_SPARSE_DGE                              } from '../../modules/local/makeSparseDge.nf'
include { BAM_TAG_HISTOGRAM                            } from '../../modules/local/bamTagHistogram.nf'
include { MERGE_BAM_TAG_HISTOGRAMS                     } from '../../modules/local/mergeBamTagHistograms.nf'
include { BUILD_CELL_FEATURES_SIMPLE                   } from '../../modules/local/buildCellFeaturesSimple.nf'
include { MERGE_MOLECULAR_BARCODE_DISTRIBUTION_BY_GENE } from '../../modules/local/mergeMolecularBarcodeDistributionByGene.nf'
include { WRITE_PROPERTIES                             } from '../../modules/local/writeProperties.nf'
include { GATHER_READ_QUALITY_METRICS                  } from '../../modules/local/gatherReadQualityMetrics.nf'
include { MERGE_READ_QUALITY_METRICS                   } from '../../modules/local/mergeReadQualityMetrics.nf'
include { MERGE_RNA_SEQ_METRICS                        } from '../../modules/local/mergeRnaSeqMetrics.nf'
include { PLOT_ALIGNMENT_SUMMARY                       } from '../../modules/local/plotAlignmentSummary.nf'
include { MERGE_CHIMERIC_READ_METRICS                  } from '../../modules/local/mergeChimericReadMetrics.nf'
include { MERGE_FILTERED_READ_METRICS                  } from '../../modules/local/mergeFilteredReadMetrics.nf'
include { CHECK_BARCODE_ACCEPTANCE_RATE                } from '../../modules/local/checkBarcodeAcceptanceRate.nf'
include { SEND_EMAIL                                   } from '../../modules/local/sendEmail.nf'
include { alignmentDir                                 } from '../../modules/local/DirectoryUtil.nf'
include { subpath                                      } from '../../modules/local/FileUtil.nf'

workflow align_locus_function_workflow {
    take:
    unmappedBams
    beadStructure
    referenceMetadataLocator

    main:
    ch_unmapped_bams = unmappedBams.map { bam ->
        def bamBase = bam.getName().replaceFirst(/\.unmapped\.bam$/, '')
        def bamIndex = bamBase.replaceFirst(/.*\./, '') as Integer
        tuple([id: bamBase, bamBase: bamBase, collectIndex: bamIndex], bam)
    }
    PREALIGNMENT_TAG_AND_TRIM(
        ch_unmapped_bams,
        params.fivePrimeAdapter,
        beadStructure,
        params.cellBarcodeTag,
        params.molecularBarcodeTag,
        params.allowedBarcodes,
        "unmapped_tagged_trimmed_filtered.bam",
    )
    ch_star_input = PREALIGNMENT_TAG_AND_TRIM.out.taggedAndTrimmedBams.map { meta, bam ->
        tuple(meta + [single_end: true], bam)
    }
    // Zamboni alignment workflow streams STAR output into SortSam, but I don't think this can be done using nf-core
    // STAR_ALIGN.  Instead, STAR_ALIGN writes BAM files to disk and FGUMI_ZIPPER sorts them.  STAR_ALIGN is
    // multi-threaded (see conf/modules.config), so its output is not in input order and the sort is required.
    // The STAR genome index directory is resolved from the STAR version pinned in
    // modules/nf-core/star/align/environment.yml (see getStarAlignVersion in ReferenceMetadataLocator.nf).

    null_file = tuple([], [])
    STAR_ALIGN(
        ch_star_input,
        tuple([], referenceMetadataLocator.starIndexDirectory),
        null_file, // no GTF
        true // ignore junctions
    )

    // FGUMI_ZIPPER sorts the STAR output and the pre-alignment BAM (queryname), merges them, and writes the result in
    // coordinate order.  Join on bamBase and order by collectIndex, which is the integer after the last dot in the bamBase.
    ch_aligned_bams = STAR_ALIGN.out.bam.map { meta, file -> tuple(meta.bamBase, file) }
    ch_prealigned_bams = PREALIGNMENT_TAG_AND_TRIM.out.taggedAndTrimmedBams.map { meta, file -> tuple(meta.bamBase, file) }
    ch_merge_input = ch_aligned_bams
        .combine(ch_prealigned_bams, by: 0)
        .map { bamBase, alignedBam, prealignedBam ->
            tuple([id: bamBase + ".merged", bamBase: bamBase, collectIndex: bamBase.replaceFirst(/.*\./, '') as Integer], alignedBam, prealignedBam)
        }

    // fgumi zipper finds the sequence dictionary relative to the reference FASTA, so it is passed in to be localized.
    FGUMI_ZIPPER(
        ch_merge_input,
        referenceMetadataLocator.referenceFasta,
        referenceMetadataLocator.sequenceDictionary
    )

    /* Java alternative (PICARD_SORTSAM -> GATK4_MERGEBAMALIGNMENT); to use it, restore this block and the includes
       and make TAG_READ_WITH_GENE_FUNCTION read GATK4_MERGEBAMALIGNMENT.out.bam.
    PICARD_SORTSAM(
        STAR_ALIGN.out.bam.map { meta, file -> tuple(meta + [id: meta.id + ".aligned_sorted"], file) },
        'queryname'
    )
    ch_aligned_sorted_bams = PICARD_SORTSAM.out.bam.map { meta, file -> tuple(meta.bamBase, file) }
    ch_merge_input_java = ch_aligned_sorted_bams
        .combine(ch_prealigned_bams, by: 0)
        .map { bamBase, alignedSortedBam, prealignedBam ->
            tuple([id: bamBase + ".merged", bamBase: bamBase, collectIndex: bamBase.replaceFirst(/.*\./, '') as Integer], alignedSortedBam, prealignedBam)
        }
    GATK4_MERGEBAMALIGNMENT(
        ch_merge_input_java,
        tuple([], referenceMetadataLocator.referenceFasta),
        tuple([], referenceMetadataLocator.sequenceDictionary)
    )
    */
    // Stick the reference name into the metadata so that it can be used downstream for naming output subdirectory.
    TAG_READ_WITH_GENE_FUNCTION(
        FGUMI_ZIPPER.out.bam.map { meta, file -> tuple(meta + [id: meta.bamBase, referenceName: referenceMetadataLocator.referenceName], file) },
        referenceMetadataLocator.gtf
    )
    doBQSR = shouldRunBqsr(params.runBqsr, referenceMetadataLocator)
    if (params.runBqsr && !doBQSR) {
        log.warn "runBqsr is true but the reference has no dbSNP VCF; skipping BQSR"
    }
    MARK_CHIMERIC_READS(
        TAG_READ_WITH_GENE_FUNCTION.out.taggedBam,
        params.strandStrategy,
        params.locusFunction,
        !doBQSR)
    // alignedBams is always the MARK_CHIMERIC_READS output.  None of the counting or metrics steps below read base
    // qualities, so they do not wait for BQSR.  alignedBqsrBams (APPLYBQSR output) is empty when BQSR is off; only donor
    // assignment needs it (see main.nf).
    alignedBams = MARK_CHIMERIC_READS.out.chimericMarkedBam
    alignedBais = MARK_CHIMERIC_READS.out.bai
    MERGE_MOLECULAR_BARCODE_DISTRIBUTION_BY_GENE(
        params.library,
        collectInOrder(MARK_CHIMERIC_READS.out.chimericTranscripts)
    )
    if (doBQSR) {
        dbsnpIntervals = referenceMetadataLocator.dbSnpIntervals.exists() ? referenceMetadataLocator.dbSnpIntervals : []
        GATK4_BASERECALIBRATOR(
            TAG_READ_WITH_GENE_FUNCTION.out.taggedBam.map { meta, file ->
                tuple(meta, file, [], dbsnpIntervals) // no index
            },
            tuple([], referenceMetadataLocator.referenceFasta),
            tuple([], [referenceMetadataLocator.gzi, referenceMetadataLocator.fai]), // Apparently GATK4_BASERECALIBRATOR needs both the fai and gzi
            tuple([], referenceMetadataLocator.sequenceDictionary),
            tuple([], referenceMetadataLocator.dbSnp),
            tuple([], referenceMetadataLocator.dbSnpIndex)
        )
        // order the tables by collectIndex but give them all the same meta
        gatherMeta = [id: params.library]
        GATK4_GATHERBQSRREPORTS(collectInOrder(GATK4_BASERECALIBRATOR.out.table).map { file -> tuple(gatherMeta, file) })

        // TODO: There has to be a simpler way, given that there is a single output table from GATK4_GATHERBQSRREPORTS.
        ch_apply_bqsr = MARK_CHIMERIC_READS.out.chimericMarkedBam
            .combine(GATK4_GATHERBQSRREPORTS.out.table)
            .map { meta, bam, _meta, table ->
                tuple(meta, bam, [], table, [])
            }
        GATK4_APPLYBQSR(
            ch_apply_bqsr,
            referenceMetadataLocator.referenceFasta,
            [referenceMetadataLocator.gzi, referenceMetadataLocator.fai],
            referenceMetadataLocator.sequenceDictionary
        )
        alignedBqsrBams = GATK4_APPLYBQSR.out.bam
        alignedBqsrBais = GATK4_APPLYBQSR.out.bai
    }
    else {
        alignedBqsrBams = channel.empty()
        alignedBqsrBais = channel.empty()
    }
    // Validate the BAM that gets published: the BQSR one if BQSR ran, otherwise the chimeric-marked one.
    publishedBams = doBQSR ? alignedBqsrBams : alignedBams
    VALIDATE_ALIGNED_SAM(publishedBams)
    VALIDATE_SAM_FILE(publishedBams, referenceMetadataLocator.referenceFasta)
    numReadsPerCellExtension = "numReads_perCell.txt.gz"
    BAM_TAG_HISTOGRAM(
        alignedBams,
        params.cellBarcodeTag,
        numReadsPerCellExtension
    )
    // BAMs complete! DGE below
    SELECT_CELLS_BY_NUM_TRANSCRIPTS(
        alignedBams,
        params.locusFunction,
        params.minimumTranscriptsPerCell,
        params.dgeMinReadMq,
        params.dgeFunctionalStrategy,
        params.strandStrategy
    )
    DIGITAL_EXPRESSION(
        alignedBams.join(SELECT_CELLS_BY_NUM_TRANSCRIPTS.out.selectedCells),
        params.locusFunction,
        params.library,
        params.strandStrategy,
        params.dgeMinReadMq,
        params.dgeFunctionalStrategy,
        params.cellBarcodeTag,
        params.molecularBarcodeTag,
        false // doMetaGenes
    )
    SINGLE_CELL_RNA_SEQ_METRICS_COLLECTOR(
        alignedBams.join(SELECT_CELLS_BY_NUM_TRANSCRIPTS.out.selectedCells),
        referenceMetadataLocator.referenceFasta,
        referenceMetadataLocator.gtf,
        referenceMetadataLocator.ribosomalIntervals,
        loadMtSequences(referenceMetadataLocator.contigGroups),
        params.cellBarcodeTag
    )
    GATHER_READ_QUALITY_METRICS(alignedBams)

    // Merging of split-bam 20-transcript DGE stuff
    selectedCellsList = collectInOrder(SELECT_CELLS_BY_NUM_TRANSCRIPTS.out.selectedCells)
    selectedCellMetricsList = collectInOrder(SELECT_CELLS_BY_NUM_TRANSCRIPTS.out.metrics)
    MERGE_CELLS_BY_NUM_TRANSCRIPTS(
        params.library,
        selectedCellsList,
        selectedCellMetricsList
    )
    MERGE_DGE_SUMMARIES(
        params.library,
        collectInOrder(DIGITAL_EXPRESSION.out.dge_summary),
        ""
    )
    MERGE_SPLIT_DGES(
        params.library,
        collectInOrder(DIGITAL_EXPRESSION.out.dge),
    )
    MERGE_SINGLE_CELL_RNA_SEQ_METRICS(
        params.library,
        collectInOrder(SINGLE_CELL_RNA_SEQ_METRICS_COLLECTOR.out.metrics),
    )
    MERGE_BAM_TAG_HISTOGRAMS(
        params.library,
        collectInOrder(BAM_TAG_HISTOGRAM.out.histogram),
        numReadsPerCellExtension,
    )
    MERGE_CHIMERIC_READ_METRICS(
        params.library,
        collectInOrder(MARK_CHIMERIC_READS.out.chimericReadMetrics),
    )
    MERGE_FILTERED_READ_METRICS(
        params.library,
        collectInOrder(PREALIGNMENT_TAG_AND_TRIM.out.allowListMetric),
    )
    MERGE_FILTERED_READ_METRICS.out.mergedFilteredReadMetrics.view( )
    CHECK_BARCODE_ACCEPTANCE_RATE(
        MERGE_FILTERED_READ_METRICS.out.mergedFilteredReadMetrics,
        params.minAllowedBarcodesFraction,
    )

    MERGE_READ_QUALITY_METRICS(
        params.library,
        collectInOrder(GATHER_READ_QUALITY_METRICS.out.readQualityMetrics),
    )
    // Note: Replaced the previous RNA-seq metrics collection with the merged RNA-seq metrics from the single-cell collector.
    MERGE_RNA_SEQ_METRICS(
        params.library,
        collectInOrder(SINGLE_CELL_RNA_SEQ_METRICS_COLLECTOR.out.rna_metrics),
    )
    PLOT_ALIGNMENT_SUMMARY(
        params.library,
        MERGE_READ_QUALITY_METRICS.out.mergedReadQualityMetrics,
        MERGE_RNA_SEQ_METRICS.out.mergedRnaSeqMetrics,
    )

    finalMeta = [id: params.library, library: params.library, referenceName: referenceMetadataLocator.referenceName]
    alignmentSubDir = alignmentDir(tuple(finalMeta, []))
    fullAlignmentDir = subpath(params.outdir, alignmentSubDir)
    SEND_EMAIL(
        "Alignment Summary for ${params.library}",
        "Alignment for library ${params.library} in ${fullAlignmentDir}.",
        params.email,
        PLOT_ALIGNMENT_SUMMARY.out.alignment_summary_pdf,
    )

    MAKE_SPARSE_DGE(
        MERGE_SPLIT_DGES.out.dge.map { f -> tuple(finalMeta, f) }
    )

    BUILD_CELL_FEATURES_SIMPLE(
        params.library,
        params.minimumTranscriptsPerCell,
        MERGE_DGE_SUMMARIES.out.mergedDgeSummaries,
        MERGE_SINGLE_CELL_RNA_SEQ_METRICS.out.mergedSingleCellRnaSeqMetrics,
        MERGE_BAM_TAG_HISTOGRAMS.out.mergedBamTagHistograms,
    )
    workflowProperties = [
        submitter: getUserName(),
        reference: referenceMetadataLocator.referenceFasta.toUriString(),
        referenceOverride: params.referenceOverride,
        starAlignVersion: params.starAlignVersion,
        strandStrategy: params.strandStrategy,
        locusFunction: params.locusFunction,
        dgeMinReadMq: params.dgeMinReadMq,
        dgeFunctionalStrategy: params.dgeFunctionalStrategy,
        minimumTranscriptsPerCell: params.minimumTranscriptsPerCell,
        molecularBarcodeTag: params.molecularBarcodeTag,
        runBqsr: params.runBqsr,
        stage: 'alignment'
    ]
    WRITE_PROPERTIES(workflowProperties)

    // Add meta for exporting
    sizeSelectedCells = addMeta(finalMeta, MERGE_CELLS_BY_NUM_TRANSCRIPTS.out.mergedCells)
    sizeSelectedCellsMetrics = addMeta(finalMeta, MERGE_CELLS_BY_NUM_TRANSCRIPTS.out.mergedCellsMetrics)
    dgeSummary = addMeta(finalMeta, MERGE_DGE_SUMMARIES.out.mergedDgeSummaries)
    dge = addMeta(finalMeta, MERGE_SPLIT_DGES.out.dge)
    singleCellRnaSeqMetrics = addMeta(finalMeta, MERGE_SINGLE_CELL_RNA_SEQ_METRICS.out.mergedSingleCellRnaSeqMetrics)
    cellFeatures = BUILD_CELL_FEATURES_SIMPLE.out.cell_features.map { f -> tuple(finalMeta, f) }
    sparseDgeMatrix = MAKE_SPARSE_DGE.out.matrix
    sparseDgeFeatures = MAKE_SPARSE_DGE.out.features
    sparseDgeBarcodes = MAKE_SPARSE_DGE.out.barcodes
    chimericReadMetrics = addMeta(finalMeta, MERGE_CHIMERIC_READ_METRICS.out.mergedChimericReadMetrics)
    chimericTranscripts = addMeta(finalMeta, MERGE_MOLECULAR_BARCODE_DISTRIBUTION_BY_GENE.out.chimericTranscripts)
    outputProperties = addMeta(finalMeta, WRITE_PROPERTIES.out)
    readQualityMetrics = addMeta(finalMeta, MERGE_READ_QUALITY_METRICS.out.mergedReadQualityMetrics)
    rnaSeqMetrics = addMeta(finalMeta, MERGE_RNA_SEQ_METRICS.out.mergedRnaSeqMetrics)
    alignmentSummaryPdf = addMeta(finalMeta, PLOT_ALIGNMENT_SUMMARY.out.alignment_summary_pdf)
    readsPerCell = addMeta(finalMeta, MERGE_BAM_TAG_HISTOGRAMS.out.mergedBamTagHistograms)
    allowListMetrics = addMeta(finalMeta, MERGE_FILTERED_READ_METRICS.out.mergedFilteredReadMetrics)

    emit:
    properties               = outputProperties
    alignedBam               = alignedBams
    alignedBai               = alignedBais
    alignedBqsrBam           = alignedBqsrBams
    alignedBqsrBai           = alignedBqsrBais
    chimericReadMetrics      = chimericReadMetrics
    chimericTranscripts      = chimericTranscripts
    sizeSelectedCells        = sizeSelectedCells
    sizeSelectedCellsMetrics = sizeSelectedCellsMetrics
    dgeSummary               = dgeSummary
    dge                      = dge
    singleCellRnaSeqMetrics  = singleCellRnaSeqMetrics
    sparseDgeMatrix          = sparseDgeMatrix
    sparseDgeFeatures        = sparseDgeFeatures
    sparseDgeBarcodes        = sparseDgeBarcodes
    cellFeatures             = cellFeatures
    readQualityMetrics       = readQualityMetrics
    rnaSeqMetrics            = rnaSeqMetrics
    alignmentSummaryPdf      = alignmentSummaryPdf
    readsPerCell             = readsPerCell
    allowListMetrics         = allowListMetrics
}
