/*
========================================================================================
    IMPORT LOCAL MODULES/SUBWORKFLOWS
========================================================================================
*/

//
// MODULES: Local to the pipeline
//
include { PROTEOMICSLFQ } from '../modules/local/openms/proteomicslfq/main'
include { PROTEOMICSLFQ_DETECT } from '../modules/local/openms/proteomicslfq_detect/main'
include { QPX_OPENMSCONSENSUS } from '../modules/bigbio/qpx/openmsconsensus/main'
include { PREPARE_LFQ_GROUPS; group_lfq_inputs; lfq_group_runs } from '../modules/local/prepare_lfq_groups/main'

//
// SUBWORKFLOWS: Consisting of a mix of local and nf-core/modules
//
include { ID } from '../subworkflows/local/id/main'
include { batchControl; searchBatches } from '../subworkflows/local/utils_nfcore_quantms_pipeline'

/*
========================================================================================
    RUN MAIN WORKFLOW
========================================================================================
*/


workflow LFQ {
    take:
    ch_file_preparation_results
    ch_expdesign
    ch_database_wdecoy

    main:

    ch_software_versions = channel.empty()

    //
    // SUBWORKFLOWS: ID
    //
    ID(ch_file_preparation_results, ch_database_wdecoy, ch_expdesign)
    ch_software_versions = ch_software_versions.mix(ID.out.versions)

    //
    // MODULE: PROTEOMICSLFQ
    //
    // Settings that shape feature detection. Detecting and combining tasks must agree on them,
    // since ProteomicsLFQ rejects feature checkpoints written with different settings.
    def feature_args = proteomicsLfqFeatureArgs()
    // Reuse the single search database for every quantification group.
    ch_lfq_database = ch_database_wdecoy.first()
    ch_lfq_runs = ch_file_preparation_results.join(ID.out.id_results)
    ch_lfq_groups = channel.empty()
    if (params.lfq_group_by) {
        def groupColumns = params.lfq_group_by.split(',').collect { it.trim() }
        PREPARE_LFQ_GROUPS(file(params.input), ch_expdesign, groupColumns)
        ch_software_versions = ch_software_versions.mix(PREPARE_LFQ_GROUPS.out.versions)
        ch_lfq_groups = PREPARE_LFQ_GROUPS.out.manifest
    }

    if (params.lfq_distributed_featurefinding && params.quantification_method == 'feature_intensity') {
        // Each run with its LFQ group: [group_id, design, sdrf, meta, ms_file, id_file]. Without --lfq_group_by,
        // all runs form one group with the whole design and SDRF.
        if (params.lfq_group_by) {
            ch_group_runs = lfq_group_runs(ch_lfq_runs, PREPARE_LFQ_GROUPS.out.manifest)
        } else {
            ch_group_runs = ch_lfq_runs
                .combine(ch_expdesign)
                .map { meta, ms_file, id_file, design -> [ 'all', design, file(params.input), meta, ms_file, id_file ] }
        }

        // Scatter: feature detection tasks of one MS run each (or of --lfq_feature_batch_size runs, or
        // --lfq_feature_batches balanced batches per LFQ group), each writing one ProteomicsLFQ feature checkpoint
        // per run. Batches never mix LFQ groups: a run is detected with the design of its own group.
        // Nextflow caches these tasks individually, so -resume only re-detects batches whose runs, inputs or
        // detection settings changed; FDR, inference and quantification settings only re-run the combining task.
        def lfq_batching = batchControl(params, 'lfq_feature_batch_size', 'lfq_feature_batches')
        if (lfq_batching.size == null && lfq_batching.count == null) {
            // Default: one run per task, started as soon as the run's identifications are ready.
            ch_plfq_batches = ch_group_runs.map { group_id, design, _sdrf, meta, ms_file, id_file ->
                [group_id, meta.mzml_id, [meta], [ms_file], [id_file], design]
            }
        } else {
            ch_plfq_batches = ch_group_runs
                .collect(flat: false)
                .flatMap { runs ->
                    def designs = runs.collectEntries { r -> [(r[0]): r[1]] }
                    searchBatches(runs.collect { r -> [r[3] + [lfq_group: r[0]], r[4], r[5]] }, { meta -> meta.lfq_group }, lfq_batching.size, lfq_batching.count)
                        .collect { batch_id, metas, ms_files, id_files ->
                            def group_id = metas[0].lfq_group
                            [group_id, batch_id, metas, ms_files, id_files, designs[group_id]]
                        }
                }
        }
        PROTEOMICSLFQ_DETECT(ch_plfq_batches, ch_lfq_database, feature_args)
        ch_software_versions = ch_software_versions.mix(PROTEOMICSLFQ_DETECT.out.versions.first())

        // Gather: per LFQ group, align, link, infer and quantify the group's runs from their checkpoints.
        ch_group_inputs = ch_group_runs
            .map { group_id, design, sdrf, _meta, _ms_file, _id_file -> [group_id, design, sdrf] }
            .unique()
        ch_quant_inputs = PROTEOMICSLFQ_DETECT.out.checkpoint
            .map { group_id, _batch_id, checkpoints -> [group_id, checkpoints] }
            .groupTuple()
            .map { group_id, batches -> [group_id, batches.collectMany { checkpoints -> checkpoints }.sort { a, b -> a.name <=> b.name }] }
            .join(ch_group_inputs, failOnDuplicate: true, failOnMismatch: true)
            .map { _group_id, checkpoints, design, sdrf -> [[], [], design, sdrf, checkpoints] }
    } else {
        if (params.lfq_distributed_featurefinding) {
            log.info "Spectral counting does not detect features: running ProteomicsLFQ as a single task."
        }
        if (params.lfq_group_by) {
            ch_quant_inputs = group_lfq_inputs(ch_lfq_runs, PREPARE_LFQ_GROUPS.out.manifest)
        } else {
            ch_quant_inputs = ch_lfq_runs
                .toList()
                .filter { !it.isEmpty() }
                .map { runs -> tuple(runs.collect { it[1] }, runs.collect { it[2] }) }
                .combine(ch_expdesign)
                .map { mzmls, ids, design -> tuple(mzmls, ids, design, file(params.input)) }
        }
        // No feature checkpoints: ProteomicsLFQ detects the features itself.
        ch_quant_inputs = ch_quant_inputs.map { mzmls, ids, design, sdrf -> [mzmls, ids, design, sdrf, []] }
    }
    PROTEOMICSLFQ(ch_quant_inputs, ch_lfq_database, feature_args)
    ch_software_versions = ch_software_versions.mix(PROTEOMICSLFQ.out.versions)

    //
    // MODULE: QPX_OPENMSCONSENSUS  -- convert the OpenMS consensusXML + SDRF into the
    // final clean QPX dataset + MuData (the published quantification artifact).
    //
    QPX_OPENMSCONSENSUS(
        PROTEOMICSLFQ.out.out_consensusXML,
        params.accession ?: '',
        // The database the search used. qpx fills null pg.sequence_coverage,
        // pg.molecular_weight and feature.pg_positions from it; decoy entries are
        // skipped, so the with-decoy database is safe to pass.
        ch_lfq_database,
    )
    ch_software_versions = ch_software_versions.mix(QPX_OPENMSCONSENSUS.out.versions)

    ID.out.psmrescoring_results
        .map { it -> it[1] }
        .set { ch_pmultiqc_ids }

    ID.out.ch_consensus_results
        .map { it -> it[1] }
        .set { ch_pmultiqc_consensus }

    emit:
    ch_pmultiqc_ids         = ch_pmultiqc_ids
    ch_pmultiqc_consensus   = ch_pmultiqc_consensus
    final_result            = QPX_OPENMSCONSENSUS.out.qpx_dataset
    versions                = ch_software_versions
    msstats_in              = PROTEOMICSLFQ.out.out_msstats
    lfq_groups              = ch_lfq_groups
}

//
// ProteomicsLFQ options that shape feature detection (part of the feature checkpoint fingerprint;
// shared by PROTEOMICSLFQ_DETECT and PROTEOMICSLFQ, so -resume re-detects when any of them changes)
//
def proteomicsLfqFeatureArgs() {
    return [
        "-quantification_method ${params.quantification_method}",
        "-targeted_only ${params.targeted_only}",
        "-feature_with_id_min_score ${params.feature_with_id_min_score}",
        params.targeted_only == false ? "-feature_without_id_min_score ${params.feature_without_id_min_score}" : '',
        "-mass_recalibration ${params.mass_recalibration}",
        "-Seeding:algorithm ${params.lfq_seeding_algorithm}",
        "-Seeding:intThreshold ${params.lfq_intensity_threshold}",
        params.quantify_decoys ? '-PeptideQuantification:quantify_decoys' : '',
        // Identification cleanup during detection depends on the protein quantification mode (only
        // strictly_unique_peptides keeps the protein_references that its uniqueness filter needs), so
        // detection must use the same mode as the combining step (OpenMS/OpenMS#10481). Being part of
        // these arguments also makes -resume re-run detection when --protein_quant changes.
        "-protein_quantification ${params.protein_quant}",
    ].findAll { arg -> arg }.join(' ')
}

/*
========================================================================================
    THE END
========================================================================================
*/
