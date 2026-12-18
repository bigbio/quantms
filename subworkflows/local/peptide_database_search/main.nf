
include { COMET } from '../../../modules/local/openms/comet/main'
include { PROSE; proseSearchSettingsKey } from '../../../modules/local/openms/prose/main'
include { batchControl; searchBatches; unbatchByStem; fileStem } from '../../local/utils_nfcore_quantms_pipeline'
include { PSM_CLEAN            } from '../../../modules/local/utils/psm_clean/main'
include { MSRESCORE_FINE_TUNING} from '../../../modules/local/utils/msrescore_fine_tuning/main'
include { MSRESCORE_FEATURES   } from '../../../modules/local/utils/msrescore_features/main'
include { SPECTRUM_FEATURES    } from '../../../modules/local/utils/spectrum_features/main'

workflow PEPTIDE_DATABASE_SEARCH {
    take:
    ch_mzmls_search
    ch_searchengine_in_db
    ch_expdesign

    main:
    (ch_id_comet, ch_versions) = [ channel.empty(), channel.empty() ]
    ch_id_rescored = channel.empty()

    // ProSE rescores its PSMs with Percolator internally; its results bypass all external rescoring steps.
    if (params.search_engines.tokenize(',').contains("prose")) {
        // Batches of runs with identical search settings (by default one batch per settings group), so that
        // each ProSE task builds its fragment index once for all of its runs (--prose_batch_size/--prose_batches).
        def prose_batching = batchControl(params, 'prose_batch_size', 'prose_batches')
        ch_prose_batches = ch_mzmls_search
            .collect(flat: false)
            .flatMap { runs -> searchBatches(runs, { meta -> proseSearchSettingsKey(meta) }, prose_batching.size, prose_batching.count) }

        PROSE(ch_prose_batches.combine(ch_searchengine_in_db))
        ch_versions = ch_versions.mix(PROSE.out.versions)
        // Back to one [meta, idparquet] per run: run i of a batch has the output named after its spectrum file.
        ch_id_rescored = PROSE.out.id_files_prose
            .join(ch_prose_batches.map { batch_id, _metas, ms_files -> [batch_id, ms_files.collect { f -> fileStem(f) }] })
            .flatMap { _batch_id, metas, outputs, stems -> unbatchByStem(metas, stems, outputs instanceof List ? outputs : [outputs], '_prose.idparquet') }
    }

    if (params.search_engines.contains("comet")) {
        COMET(ch_mzmls_search.combine(ch_searchengine_in_db))
        ch_versions = ch_versions.mix(COMET.out.versions)
        ch_id_comet = ch_id_comet.mix(COMET.out.id_files_comet)
    }

    if (params.skip_rescoring != true) {
        if (params.ms2features_enable == true){
            // Only add ms2_model_dir if it's actually set and not empty
            // Handle cases where parameter might be empty string, null, boolean true, or whitespace
            // When --ms2features_model_dir is passed with no value, Nextflow may set it to boolean true
            if (params.ms2features_model_dir && params.ms2features_model_dir != true) {
                ms2_model_dir = channel.from(file(params.ms2features_model_dir, checkIfExists: true))
            } else {
                // create a fake channel when don't specify model dir
                ms2_model_dir = channel.from(file("pretrained_models"))
            }

            if (params.ms2features_fine_tuning == true) {
                if (params.ms2features_generators.toLowerCase().contains('ms2pip')) {
                    error('Fine tuning only supports AlphaPeptdeep. Please set --ms2features_generators to include "alphapeptdeep" instead of "ms2pip".')
                } else {

                    // Preparing train datasets (sampled from the Comet results) and fine tuning MS2 model
                    train_datasets = ch_id_comet
                        .combine(ch_mzmls_search, by: 0)
                        .toSortedList()
                        .flatMap()
                        .randomSample(params.fine_tuning_sample_run, 2025)
                        .groupTuple(by: 3)

                    MSRESCORE_FINE_TUNING(train_datasets.combine(ms2_model_dir))
                    ch_versions = ch_versions.mix(MSRESCORE_FINE_TUNING.out.versions)

                    ch_id_comet.combine(ch_mzmls_search, by: 0)
                        .combine(MSRESCORE_FINE_TUNING.out.model_weight).set{ ch_id_rescoring }

                    MSRESCORE_FEATURES(ch_id_rescoring)
                    ch_versions = ch_versions.mix(MSRESCORE_FEATURES.out.versions)
                    ch_id_files_feats = MSRESCORE_FEATURES.out.idparquet

                }
            } else{
                ch_id_comet.combine(ch_mzmls_search, by: 0)
                    .combine(ms2_model_dir).set{ ch_id_rescoring }
                MSRESCORE_FEATURES(ch_id_rescoring)
                ch_versions = ch_versions.mix(MSRESCORE_FEATURES.out.versions)
                ch_id_files_feats = MSRESCORE_FEATURES.out.idparquet
            }

            // Add SNR features to percolator
            if (params.ms2features_snr) {
                SPECTRUM_FEATURES(ch_id_files_feats.combine(ch_mzmls_search, by: 0))
                ch_id_files_out = SPECTRUM_FEATURES.out.id_files_snr
                ch_versions = ch_versions.mix(SPECTRUM_FEATURES.out.versions)
            } else {
                ch_id_files_out = ch_id_files_feats
            }

        } else {
            ch_id_files_out = ch_id_comet
        }

    } else if (params.psm_clean == true) {
        PSM_CLEAN(ch_id_comet.combine(ch_mzmls_search, by: 0))
        ch_id_files_out = PSM_CLEAN.out.idparquet
        ch_versions = ch_versions.mix(PSM_CLEAN.out.versions)
    } else {
        ch_id_files_out = ch_id_comet
    }

    emit:
    ch_id_files_idx = ch_id_files_out   // identifications that still need Percolator rescoring
    ch_id_files_rescored = ch_id_rescored // identifications already rescored by the search engine (ProSE)
    versions        = ch_versions
}
