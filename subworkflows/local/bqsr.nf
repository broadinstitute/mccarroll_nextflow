include { GATK4_BASERECALIBRATOR  } from '../../modules/nf-core/gatk4/baserecalibrator/main'
include { GATK4_GATHERBQSRREPORTS } from '../../modules/nf-core/gatk4/gatherbqsrreports/main'
include { GATK4_APPLYBQSR         } from '../../modules/nf-core/gatk4/applybqsr/main'
include { VALIDATE_ALIGNED_SAM    } from '../../modules/local/validateAlignedSam.nf'
include { VALIDATE_SAM_FILE       } from '../../modules/local/validateSamFile.nf'
include { collectInOrder          } from '../../modules/local/workflowUtil.nf'

// Base quality score recalibration.  The recalibration table is built from every shard of the library; it is applied
// only to the shards in applyBams.  In a full run that is every shard.  On a restart it is the shards whose BQSR BAM
// was not published by the earlier run (see main.nf).
workflow bqsr_workflow {
    take:
    recalBams                // tuple(meta, bam): the TAG_READ_WITH_GENE_FUNCTION BAM of every shard
    applyBams                // tuple(meta, bam): the MARK_CHIMERIC_READS BAMs to recalibrate
    referenceMetadataLocator

    main:
    dbsnpIntervals = referenceMetadataLocator.dbSnpIntervals.exists() ? referenceMetadataLocator.dbSnpIntervals : []
    GATK4_BASERECALIBRATOR(
        recalBams.map { meta, file ->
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
    ch_apply_bqsr = applyBams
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
    // These are the BAMs that get published, so validate them.
    VALIDATE_ALIGNED_SAM(GATK4_APPLYBQSR.out.bam)
    VALIDATE_SAM_FILE(GATK4_APPLYBQSR.out.bam, referenceMetadataLocator.referenceFasta)

    emit:
    bam = GATK4_APPLYBQSR.out.bam
    bai = GATK4_APPLYBQSR.out.bai
}
