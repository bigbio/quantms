process PROSE {
    tag "${batch_id} (${ms_files.size()} run${ms_files.size() == 1 ? '' : 's'})"
    label 'process_medium'
    label 'openms'

    container "${ workflow.containerEngine == 'singularity' && !task.ext.singularity_pull_docker_container ?
        'oras://ghcr.io/openms/openms-tools-thirdparty-sif@sha256:0cdb19e52d3ff534390ffdedcb19c242fe30ae3b3dcd0e47c1ca1788030a8cac' :
        'ghcr.io/openms/openms-tools-thirdparty@sha256:c9b4b871f8c5edcc588ffa7759eb709eb827713e44c003066b6436bae5899637' }"

    // One ProSE invocation searches an ordered batch of runs that share their search settings (see
    // proseSearchSettingsKey): the fragment index is built once and reused for all runs, while
    // rescoring and the PSM FDR stay per run. Each run gets its own idparquet, named after its input.
    input:
    tuple val(batch_id), val(metas), path(ms_files, arity: '1..*'), path(database)

    output:
    tuple val(batch_id), val(metas), path("*_prose.idparquet", arity: '1..*'), emit: id_files_prose
    path "prose_${batch_id}_summary.yaml", emit: summary
    path "versions.yml", emit: versions
    path "*.log", emit: log

    script:
    def args = task.ext.args ?: ''
    if (metas.size() != ms_files.size()) {
        error("PROSE ${batch_id}: ${metas.size()} run records for ${ms_files.size()} spectrum files")
    }
    def keys = metas.collect { m -> proseSearchSettingsKey(m) }.unique()
    if (keys.size() != 1) {
        error("PROSE ${batch_id}: runs with different search settings cannot share a ProSE task: ${keys}")
    }
    def meta = metas[0]
    // ProSE requires enzyme specificity for both termini; 'unspecific cleavage' maps to no specificity.
    def specificity = [fully: 'full', semi: 'semi', none: 'none'][params.num_enzyme_termini]
    if (meta.enzyme == 'unspecific cleavage') {
        specificity = 'none'
    }
    // ProSE applies Search:FDR:PSM per run after its internal Percolator rescoring (on Percolator q-values),
    // like PercolatorAdapter's -score:fdr. ProSE reads 0 as "no filtering", so 0 is rejected (see workflows/quantms.nf).
    if (!(params.run_fdr_cutoff > 0)) {
        error("ProSE: --run_fdr_cutoff must be > 0 (got ${params.run_fdr_cutoff}); ProSE interprets 0 as 'no filtering'. Use 1.0 to keep all PSMs.")
    }
    if (specificity == null) {
        error("ProSE: unsupported --num_enzyme_termini '${params.num_enzyme_termini}' (valid: fully, semi, none)")
    }

    def iso_range = (params.isotope_error_range ?: '0,1').tokenize(',')
    def precursor_tol = meta.precursormasstolerance
    def mods_fixed = meta.fixedmodifications.tokenize(',').collect { mod -> "'$mod'" }.join(' ')
    def mods_var = meta.variablemodifications.tokenize(',').collect { mod -> "'$mod'" }.join(' ')
    def n = ms_files.size()
    def inputs = ms_files.collect { f -> f.name }
    def outputs = ms_files.collect { f -> "${f.baseName}_prose.idparquet" }
    def log_file = "prose_${batch_id}.log"
    def summary_file = "prose_${batch_id}_summary.yaml"

    """
    # ProSE rescoring with its in-process Percolator is mandatory in quantms: downstream steps need Percolator PEPs.
    # FDR:protein 0 keeps the evaluation per run: no pooled protein FDR across the runs of this batch.
    ProSE \\
        -in ${inputs.join(' ')} \\
        -database "${database}" \\
        -out ${outputs.join(' ')} \\
        -summary_out ${summary_file} \\
        -Search:rescore true \\
        -threads $task.cpus \\
        -Search:enzyme "${meta.enzyme}" \\
        -Search:peptide:enzyme_specificity ${specificity} \\
        -Search:peptide:missed_cleavages $params.allowed_missed_cleavages \\
        -Search:peptide:min_size $params.min_peptide_length \\
        -Search:peptide:max_size $params.max_peptide_length \\
        -Search:peptide:clip_nterm_methionine ${params.met_excision ? 'true' : 'false'} \\
        -Search:precursor:mass_tolerance_lower ${precursor_tol} \\
        -Search:precursor:mass_tolerance_upper ${precursor_tol} \\
        -Search:precursor:mass_tolerance_unit ${meta.precursormasstoleranceunit} \\
        -Search:precursor:min_charge $params.min_precursor_charge \\
        -Search:precursor:max_charge $params.max_precursor_charge \\
        -Search:precursor:isotope_error_min ${iso_range[0]} \\
        -Search:precursor:isotope_error_max ${iso_range[1]} \\
        -Search:fragment:mass_tolerance ${meta.fragmentmasstolerance} \\
        -Search:fragment:mass_tolerance_unit ${meta.fragmentmasstoleranceunit} \\
        -Search:modifications:fixed ${mods_fixed} \\
        -Search:modifications:variable ${mods_var} \\
        -Search:modifications:variable_max_per_peptide $params.max_mods \\
        -Search:report:top_hits $params.num_hits \\
        -Search:decoys auto \\
        -Search:decoy_prefix '${params.decoy_string}' \\
        -Search:FDR:PSM ${params.run_fdr_cutoff} \\
        -Search:FDR:protein 0 \\
        -Search:peptdeep:enable ${params.prose_peptdeep ? 'true' : 'false'} \\
        -Search:peptdeep:instrument ${params.prose_peptdeep_instrument} \\
        -debug $params.db_debug \\
        $args \\
        2>&1 | tee ${log_file}

    # Fail loudly instead of silently continuing with unrescored or self-generated-decoy results.
    fail() { echo "ERROR: \$1 See ${log_file}." >&2; exit 1; }
    grep -q 'decoy_mode: "external"' ${summary_file} \\
        || fail "ProSE did not use the target-decoy database provided by quantms (see decoy_mode in ${summary_file})."
    grep -q '^files_failed: 0\$' ${summary_file} \\
        || fail "ProSE failed to search some of the runs of batch ${batch_id} (see ${summary_file})."
    grep -Eq 'Percolator +: rescored ${n} / ${n} file' ${log_file} \\
        || fail "ProSE did not rescore every run of batch ${batch_id} with Percolator (too few PSMs or decoys?)."
    # A run that Percolator cannot rescore on its own would get a model trained on the other runs of the batch,
    # which a run searched alone would not. That would make results depend on batching, so it is rejected.
    if grep -Eq 'Skipping Percolator rescoring for|Percolator could not rescore (this input|any input) on its own' ${log_file}; then
        fail "ProSE could not rescore every run of batch ${batch_id} on its own (model transferred from or pooled with other runs). Search these runs with more data, or check the input."
    fi

    # Per-run evidence: every output is Percolator-rescored, covers its own input and, with PeptDeep, carries
    # predicted features. Checked on the written results rather than on log counts.
    inputs=(${inputs.collect { "'${it}'" }.join(' ')})
    outputs=(${outputs.collect { "'${it}'" }.join(' ')})
    for i in \${!outputs[@]}; do
        IDFileConverter -in "\${outputs[\$i]}" -out prose_check.idXML -threads 1 > prose_check.log 2>&1 \\
            || { cat prose_check.log >&2; fail "cannot read \${outputs[\$i]}."; }
        hits=\$(grep -c '<PeptideHit ' prose_check.idXML || true)
        peps=\$(grep -c 'name="percolator_pep"' prose_check.idXML || true)
        [ "\$hits" -gt 0 ] || fail "ProSE reported no PSMs for \${inputs[\$i]}."
        grep -q 'search_engine="Percolator"' prose_check.idXML && [ "\$peps" -eq "\$hits" ] \\
            || fail "\${outputs[\$i]} is not Percolator-rescored (\$peps of \$hits PSMs with a Percolator PEP)."
        grep 'name="spectra_data"' prose_check.idXML | grep -qF "\${inputs[\$i]}" \\
            || fail "\${outputs[\$i]} does not refer to its input \${inputs[\$i]}."
        if [ "${params.prose_peptdeep}" = "true" ]; then
            predicted=\$(grep -c 'name="ms2_cosine"' prose_check.idXML || true)
            [ "\$predicted" -gt 0 ] \\
                || fail "ProSE did not add PeptDeep predicted features for \${inputs[\$i]} (OpenMS without ONNX support or missing models?); use --prose_peptdeep false to rescore without predicted features."
            echo "\${inputs[\$i]}: \$hits PSMs, Percolator-rescored, \$predicted with PeptDeep predicted features" | tee -a ${log_file}
        else
            echo "\${inputs[\$i]}: \$hits PSMs, Percolator-rescored" | tee -a ${log_file}
        fi
        rm -f prose_check.idXML prose_check.log
    done

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        ProSE: \$(ProSE 2>&1 | grep -E '^Version(.*)' | sed 's/Version: //g' | cut -d ' ' -f 1)
    END_VERSIONS
    """

}

//
// Search settings that ProSE takes from the run metadata (everything else is a pipeline parameter, the same for
// all runs). Runs share a ProSE task only if these agree; all of them are passed to ProSE above.
//
def proseSearchSettingsKey(Map meta) {
    return [
        enzyme: meta.enzyme,
        precursor_tolerance: meta.precursormasstolerance,
        precursor_tolerance_unit: meta.precursormasstoleranceunit,
        fragment_tolerance: meta.fragmentmasstolerance,
        fragment_tolerance_unit: meta.fragmentmasstoleranceunit,
        fixed_modifications: meta.fixedmodifications,
        variable_modifications: meta.variablemodifications,
    ].collectEntries { k, v -> [k, v == null ? null : v.toString()] }
}
