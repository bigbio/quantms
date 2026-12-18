include { lfq_group_runs; lfq_single_group_runs; lfq_detect_batches; lfq_combine_inputs } from '../main'

// Scatter and gather of distributed LFQ feature detection, with a fake detection step: each batch "writes"
// the checkpoint <run>.featureParquet of each of its runs, except for the runs of drop_group (a detection
// that produced nothing for a group).
workflow DISTRIBUTED_TEST {
    take:
    ch_runs
    ch_manifest   // LFQ group table, or null for the single group of runs without --lfq_group_by
    size
    count
    drop_group

    main:
    ch_group_runs = ch_manifest != null
        ? lfq_group_runs(ch_runs, ch_manifest)
        : lfq_single_group_runs(ch_runs, channel.value(file('design.tsv')), file('input.sdrf.tsv'))
    ch_batches = lfq_detect_batches(ch_group_runs, size, count)
    ch_checkpoints = ch_batches
        .filter { groupId, _batchId, _metas, _mzmls, _ids, _design -> groupId != drop_group }
        .map { groupId, batchId, _metas, mzmls, _ids, _design ->
            tuple(groupId, batchId, mzmls.collect { mzml -> file("/checkpoints/${mzml.baseName}.featureParquet") })
        }
    ch_inputs = lfq_combine_inputs(ch_group_runs, ch_checkpoints)

    emit:
    // [group, batch id, run ids, spectra, identifications, design]
    batches = ch_batches.map { groupId, batchId, metas, mzmls, ids, design ->
        tuple(groupId, batchId,
            metas.collect { meta -> meta.mzml_id }.join('|'),
            mzmls.collect { f -> f.name }.join('|'),
            ids.collect { f -> f.name }.join('|'),
            design.name)
    }
    // [design, SDRF, number of spectra, number of identifications, checkpoints]
    inputs = ch_inputs.map { mzmls, ids, design, sdrf, checkpoints ->
        tuple(design.name, sdrf.name, mzmls.size(), ids.size(), checkpoints.collect { f -> f.name }.join('|'))
    }
}
