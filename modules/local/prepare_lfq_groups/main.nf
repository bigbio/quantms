include { searchBatches } from '../../../subworkflows/local/utils_nfcore_quantms_pipeline'

process PREPARE_LFQ_GROUPS {
    tag "${sdrf.baseName}"
    label 'process_single'

    container "${ workflow.containerEngine == 'singularity' && !task.ext.singularity_pull_docker_container ?
        'https://depot.galaxyproject.org/singularity/quantms-utils:0.0.31--pyhdfd78af_0' :
        'biocontainers/quantms-utils:0.0.31--pyhdfd78af_0' }"

    input:
    path(sdrf)
    path(expdes)
    val(columns)

    output:
    path 'lfq_groups.tsv', emit: manifest
    path 'lfq_group_*.tsv', emit: designs
    path 'versions.yml', emit: versions

    script:
    def columnArgs = columns.collect { "--column '${it.replace("'", "'\"'\"'")}'" }.join(' ')
    """
    quantmsutilsc splitlfqgroups \\
        --sdrf '${sdrf}' \\
        --design '${expdes}' \\
        ${columnArgs}

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        quantms-utils: \$(pip show quantms-utils | grep "Version" | awk -F ': ' '{print \$2}')
    END_VERSIONS
    """
}

// Assign each run to its LFQ group: [groupId, design, groupSdrf, meta, mzml, ids], one entry per run.
// Fails if a run of the manifest has no search result, or a search result has no group.
def lfq_group_runs(ch_runs, ch_manifest) {
    def ch_group_runs = ch_manifest
        .map { manifest -> tuple(manifest.parent, manifest) }
        .splitCsv(elem: 1, header: true, sep: '\t')
        .map { directory, row ->
            tuple(row.run_id, row.group_id, directory.resolve(row.design_file), directory.resolve(row.sdrf_file))
        }
    return ch_runs
        .map { meta, mzml, ids -> tuple(mzml.baseName, meta, mzml, ids) }
        .join(ch_group_runs, failOnDuplicate: true, failOnMismatch: true)
        .map { run, meta, mzml, ids, groupId, design, groupSdrf -> tuple(groupId, design, groupSdrf, meta, mzml, ids) }
}

// Keep the run/design/SDRF association in one tuple even when groups finish out of order.
def group_lfq_inputs(ch_runs, ch_manifest) {
    return lfq_group_runs(ch_runs, ch_manifest)
        .map { groupId, design, groupSdrf, meta, mzml, ids -> tuple(groupId, design, groupSdrf, mzml, ids) }
        .groupTuple(by: [0, 1, 2])
        .map { groupId, design, groupSdrf, mzmls, ids -> tuple(mzmls, ids, design, groupSdrf) }
}

// Without --lfq_group_by, all runs form one LFQ group ('all') with the whole design and SDRF, in the per-run
// shape of lfq_group_runs: [groupId, design, sdrf, meta, mzml, ids].
def lfq_single_group_runs(ch_runs, ch_design, sdrf) {
    return ch_runs
        .combine(ch_design)
        .map { meta, mzml, ids, design -> tuple('all', design, sdrf, meta, mzml, ids) }
}

// Scatter for distributed feature detection: the runs of lfq_group_runs as detection batches
// [groupId, batchId, metas, mzmls, ids, design]. Without a batch size or count, one batch per run, emitted as
// soon as the run is ready; otherwise the runs of each group are batched on their own (see searchBatches), so a
// batch never mixes groups and each run is detected with the design of its own group.
def lfq_detect_batches(ch_group_runs, Integer size, Integer count) {
    if (size == null && count == null) {
        return ch_group_runs.map { groupId, design, _sdrf, meta, mzml, ids ->
            tuple(groupId, meta.mzml_id, [meta], [mzml], [ids], design)
        }
    }
    return ch_group_runs
        .collect(flat: false)
        .flatMap { runs ->
            def designs = runs.collectEntries { r -> [(r[0]): r[1]] }
            searchBatches(runs.collect { r -> [r[3] + [lfq_group: r[0]], r[4], r[5]] }, { meta -> meta.lfq_group }, size, count)
                .collect { batchId, metas, mzmls, ids ->
                    def groupId = metas[0].lfq_group
                    tuple(groupId, batchId, metas, mzmls, ids, designs[groupId])
                }
        }
}

// Gather for distributed feature detection: the feature checkpoints [groupId, batchId, checkpoints] of all
// batches, collected per group into one PROTEOMICSLFQ input in combining mode (no runs; the group's design,
// SDRF and its checkpoints sorted by name). Fails if a group has no checkpoints or checkpoints have no group.
def lfq_combine_inputs(ch_group_runs, ch_checkpoints) {
    def ch_groups = ch_group_runs
        .map { groupId, design, sdrf, _meta, _mzml, _ids -> tuple(groupId, design, sdrf) }
        .unique()
    return ch_checkpoints
        .map { groupId, _batchId, checkpoints -> tuple(groupId, checkpoints) }
        .groupTuple()
        .map { groupId, batches -> tuple(groupId, batches.collectMany { checkpoints -> checkpoints }.sort { a, b -> a.name <=> b.name }) }
        .join(ch_groups, failOnDuplicate: true, failOnMismatch: true)
        .map { _groupId, checkpoints, design, sdrf -> tuple([], [], design, sdrf, checkpoints) }
}
