include { collectInOrder } from './workflowUtil.nf'

def hasManualCellSelectionThresholds(params) {
    return params.minUmisPerCell != null ||
        params.maxUmisPerCell != null ||
        params.minIntronicPerCell != null ||
        params.maxIntronicPerCell != null
}

/**
 * Render outdir as a full path string, whether it arrives as a String or a java.nio Path,
 * for a local or cloud (e.g. gs://) location.
 *
 * The subtlety is the cloud case: a GCS Path's toString() returns only the in-bucket object
 * key (e.g. "/alecw/out"), dropping the "gs://bucket" prefix, whereas toUri() reproduces the
 * full "gs://bucket/alecw/out". For the default (local) filesystem, toString() is correct and
 * toUri() would wrongly prepend "file://", so we only use the URI for non-default filesystems.
 */
def outdirToString(outdir) {
    if (outdir instanceof java.nio.file.Path &&
        outdir.fileSystem != java.nio.file.FileSystems.default) {
        return outdir.toUri().toString()
    }
    return outdir.toString()
}

def buildRestartInputPaths(outdir, referenceName, library, cbrbLabel, cellSelectionLabel) {
    // Build paths via plain string concatenation so cloud URIs survive intact. Routing through
    // java.nio Paths/Path mangles them: Paths.get("gs://b/x") collapses the "//" into "gs:/b/x",
    // and a GCS Path's toString() drops the "gs://bucket" prefix entirely. Either way the
    // downstream channel.fromPath(pathPattern.toString()) calls break. channel.fromPath accepts
    // a "gs://..." string directly, so keeping these as strings is both correct and simplest.
    def root = outdirToString(outdir).replaceFirst('/+$', '')

    def alignmentDir = "${root}/${referenceName}"
    def cbrbDir = "${alignmentDir}/cbrb/${cbrbLabel}"
    def cellSelectionDir = "${cbrbDir}/cell_selection/${cellSelectionLabel}"
    def alignedBamPattern = "${library}.*.bam"
    def alignedBaiPattern = "${library}.*.bai"
    def standardAnalysisDir = "${cellSelectionDir}/standard_analysis"

    return [
        // unmapped outputs
        unmappedBamPattern: "${root}/${library}.*.unmapped.bam",
        splitBamManifest: "${root}/${library}.split_bam_manifest.gz",
        unmappedProperties: "${root}/properties.yaml",
        correctedBarcodeMetrics: "${root}/${library}.corrected_barcode_metrics",
        barcodeCounts: "${root}/${library}.expected_barcode_metrics.gz",

        // alignment outputs
        alignmentDir: alignmentDir,
        sparseDgeMatrix: "${alignmentDir}/matrix.mtx.gz",
        sparseDgeFeatures: "${alignmentDir}/features.tsv.gz",
        sparseDgeBarcodes: "${alignmentDir}/barcodes.tsv.gz",
        cellFeatures: "${alignmentDir}/${library}.cell_features.txt",
        dge: "${alignmentDir}/${library}.digital_expression.txt.gz",
        dgeSummary: "${alignmentDir}/${library}.digital_expression_summary.txt",
        chimericTranscripts: "${alignmentDir}/${library}.chimeric_transcripts.txt.gz",
        readsPerCell: "${alignmentDir}/${library}.numReads_perCell.txt.gz",
        alignedBamPattern: "${alignmentDir}/${alignedBamPattern}",
        alignedBaiPattern: "${alignmentDir}/${alignedBaiPattern}",
        preBqsrManifest: "${alignmentDir}/${library}.pre_bqsr_bams.tsv",
        readQualityMetrics: "${alignmentDir}/${library}.ReadQualityMetrics.txt",
        
        // cbrb outputs
        cbrbDir: cbrbDir,
        cbrbBarcodes: "${cbrbDir}/${library}_cell_barcodes.csv",
        cbrbNumTranscripts: "${cbrbDir}/${library}.cbrb.num_transcripts.txt",
        cbrbDge: "${cbrbDir}/${library}.cbrb.digital_expression.txt.gz",
        cbrbCellFeatures: "${cbrbDir}/${library}.cbrb.cell_features.txt",

        // cell selection outputs
        cellSelectionDir: cellSelectionDir,
        selectedCellBarcodes: "${cellSelectionDir}/${library}.selectedCellBarcodes.txt",

        // standard analysis outputs
        standardAnalysisDir: standardAnalysisDir,
        selectedDge: "${standardAnalysisDir}/${library}.selected.digital_expression.txt.gz",
        selectedDgeSummary: "${standardAnalysisDir}/${library}.selected.digital_expression_summary.txt",
        selectedSparseDgeMatrix: "${standardAnalysisDir}/matrix.mtx.gz",
        selectedSparseDgeFeatures: "${standardAnalysisDir}/features.tsv.gz",
        selectedSparseDgeBarcodes: "${standardAnalysisDir}/barcodes.tsv.gz",
        doubletCalls: "${standardAnalysisDir}/${library}.selected.scDblFinder.tsv",
    ]
}

// The pre-BQSR manifest: one line per shard, saying where in the work directory the BAMs are that BQSR reads.  When
// BQSR runs, only the BQSR BAM is published, and it arrives hours after the rest of the alignment outputs.  A run
// restarted after the alignment stage uses the manifest to finish BQSR for the shards that have no published BAM yet.
def preBqsrManifestText(rows) {
    def lines = rows.collect { row -> [row.shard, row.geneFunctionBam, row.chimericMarkedBam].join('\t') }
    return (['shard\tgene_function_bam\tchimeric_marked_bam'] + lines).join('\n') + '\n'
}

// Build the manifest from the per-shard channels of tuple(meta, bam).  Returns a channel with the manifest file, which
// is emitted when every shard has both BAMs.  shardCount is a channel with the number of shards of the library: no
// manifest is written for an incomplete set of shards (a run that is shutting down after a failure), because a restart
// would take the shards it lists to be the whole library.
def preBqsrManifestChannel(geneFunctionBams, chimericMarkedBams, shardCount, library: String) {
    def rows = geneFunctionBams
        .join(chimericMarkedBams)
        .map { meta, geneFunctionBam, chimericMarkedBam ->
            tuple(meta, [shard: meta.id, geneFunctionBam: geneFunctionBam.toUriString(), chimericMarkedBam: chimericMarkedBam.toUriString()])
        }
    return collectInOrder(rows)
        .map { orderedRows -> [orderedRows] }
        .combine(shardCount)
        .filter { orderedRows, expectedCount -> orderedRows.size() == expectedCount }
        .map { orderedRows, _expectedCount -> preBqsrManifestText(orderedRows) }
        .collectFile(name: "${library}.pre_bqsr_bams.tsv")
}

/**
 * Read the pre-BQSR manifest.  Returns one map per shard, in manifest order:
 *   id                 shard name, e.g. <library>.3
 *   publishedBam       where the BQSR BAM of the shard is published
 *   geneFunctionBam    TAG_READ_WITH_GENE_FUNCTION BAM in the work directory (BaseRecalibrator input)
 *   chimericMarkedBam  MARK_CHIMERIC_READS BAM in the work directory (ApplyBQSR input)
 *   pending            true if the BQSR BAM is not published, i.e. BQSR did not finish for this shard
 */
def readPreBqsrManifest(manifestFile, alignmentDir) {
    def shards = manifestFile.splitCsv(header: true, sep: '\t').collect { row ->
        def publishedBam = "${alignmentDir}/${row.shard}.bam"
        [
            id: row.shard,
            publishedBam: publishedBam,
            geneFunctionBam: row.gene_function_bam,
            chimericMarkedBam: row.chimeric_marked_bam,
            pending: !file(publishedBam).exists(),
        ]
    }
    if (shards.isEmpty()) {
        error("No shards listed in ${manifestFile.toUriString()}")
    }
    return shards
}

// The work-directory BAMs that are needed to finish BQSR but no longer exist.  The recalibration table is built from
// every shard, so every gene-function BAM is needed, plus the chimeric-marked BAM of each pending shard.
def missingPreBqsrBams(shards) {
    def pending = shards.findAll { shard -> shard.pending }
    if (pending.isEmpty()) {
        return []
    }
    def needed = shards.collect { shard -> shard.geneFunctionBam } + pending.collect { shard -> shard.chimericMarkedBam }
    return needed.findAll { bam -> !file(bam).exists() }
}
