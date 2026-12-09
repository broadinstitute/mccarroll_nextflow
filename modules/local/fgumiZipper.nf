process FGUMI_ZIPPER {
    tag "${meta.id}"
    label 'process_medium'

    container 'quay.io/biocontainers/fgumi:0.9.0--h54198d6_0'

    input:
    tuple val(meta), path(aligned), path(unmapped)
    path fasta
    path dict

    output:
    tuple val(meta), path("${meta.id}.bam"), emit: bam
    tuple val("${task.process}"), val('fgumi'), eval("fgumi --version 2>&1 | sed -n 's/.*fgumi *//p'"), topic: versions, emit: versions_fgumi

    script:
    def args = task.ext.args ?: ''
    // fgumi zipper looks for the dictionary as <fasta minus .gz>.dict
    def fastaNoGz = fasta.name.replaceFirst(/\.gz$/, '')
    // Thread counts per stage (override via ext in conf/modules.config).  The two big sorts are blocking, so they
    // mostly run in different phases and get all the CPUs; zipper overlaps with both, so it gets half.
    def alignedSortThreads = task.ext.alignedSortThreads ?: task.cpus
    def zipperThreads = task.ext.zipperThreads ?: Math.max(2, task.cpus.intdiv(2))
    def coordSortThreads = task.ext.coordSortThreads ?: task.cpus
    // Like the Java modules, use 80% of the task memory as the pool the tool may fill, and split that pool across the
    // three sorts (aligned, unmapped, coordinate), which can hold memory at once.  fgumi's -m is per thread.
    def usableMb = task.memory.toMega() * 0.8
    def unmappedSortThreads = 2
    def alignedSortMb = (usableMb * 0.30 / alignedSortThreads) as int
    def unmappedSortMb = (usableMb * 0.25 / unmappedSortThreads) as int
    def coordSortMb = (usableMb * 0.45 / coordSortThreads) as int
    """
    set -o pipefail
    ln -s ${dict} ${fastaNoGz}.dict

    # Both inputs are queryname-sorted by fgumi in line (same comparator on both sides; the sorted unmapped BAM also
    # gets a header that says SO:queryname, which zipper checks) and streamed into zipper.  pipefail does not see a
    # failure inside <( ), but then zipper fails on its own ("processed all unmapped reads but there are mapped reads
    # remaining").  The final coordinate sort restores the order the rest of the pipeline expects.
    fgumi zipper \\
        -i <(fgumi sort -i ${aligned} -o /dev/stdout --order queryname --compression-level 0 -@ ${alignedSortThreads} -m ${alignedSortMb}M -T /tmp) \\
        -u <(fgumi sort -i ${unmapped} -o /dev/stdout --order queryname --compression-level 0 -@ ${unmappedSortThreads} -m ${unmappedSortMb}M -T /tmp) \\
        -r ${fasta} \\
        --skip-tc-tags \\
        -t ${zipperThreads} \\
        -o - \\
        --compression-level 0 \\
    | fgumi sort \\
        -i /dev/stdin \\
        -o ${meta.id}.bam \\
        --order coordinate \\
        --compression-level 0 \\
        -@ ${coordSortThreads} \\
        -m ${coordSortMb}M \\
        -T /tmp \\
        ${args}
    """

    stub:
    """
    touch ${meta.id}.bam
    """
}
