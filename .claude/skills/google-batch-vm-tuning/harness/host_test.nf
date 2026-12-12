// VM-tuning harness: runs ONE real pipeline process on Google Batch once per "machine:cpus:memGB" entry, so machine types
// can be compared on the same input.  Nothing is published; outputs stay in the work dir.  Example below is FGUMI_ZIPPER on
// one production shard; to tune another process, change the include, the inputs and the call at the bottom.
// The include is relative to this file (repo root is four levels up); the module must exist on the checked-out branch.
include { FGUMI_ZIPPER } from '../../../../modules/local/fgumiZipper.nf'

// Inputs: the REAL paths the production task read (see SKILL.md step 1; the work-dir files are stubs).
params.star_bam  = null
params.unmapped  = null
params.ref_fasta = 'gs://mccarroll_scrnaseq_standard/metadata/reference/GRCh38_ensembl_v43/GRCh38_ensembl_v43.fasta.gz'
params.ref_dict  = 'gs://mccarroll_scrnaseq_standard/metadata/reference/GRCh38_ensembl_v43/GRCh38_ensembl_v43.dict'
// One task per entry: machine:cpus:memoryGB, comma separated.  The machine type must be EXACT (wildcards are ignored when
// Cloud Info is off).  memoryGB is the task memory request (modules derive tool memory such as sort -m from it).
params.hosts     = 'n2-standard-4:4:16'
params.reps      = 1

workflow {
    if (!params.star_bam || !params.unmapped) error "give --star_bam and --unmapped (real gs:// input paths)"
    def runs = []
    params.hosts.tokenize(',').each { h ->
        def (machine, cpus, mem) = h.tokenize(':')
        (1..(params.reps as int)).each { r ->
            runs << tuple([id: "${machine}.mem${mem}G.r${r}".toString(), machine: machine, cpus: cpus as int, mem: mem as int],
                          file(params.star_bam), file(params.unmapped))
        }
    }
    FGUMI_ZIPPER(Channel.fromList(runs), file(params.ref_fasta), file(params.ref_dict))
}
