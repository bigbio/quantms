process PROTEOMICSLFQ_DETECT {
    tag "${batch_id}"
    label 'process_medium'
    label 'openms'

    container "${ workflow.containerEngine == 'singularity' && !task.ext.singularity_pull_docker_container ?
        'oras://ghcr.io/openms/openms-tools-thirdparty-sif@sha256:0cdb19e52d3ff534390ffdedcb19c242fe30ae3b3dcd0e47c1ca1788030a8cac' :
        'ghcr.io/openms/openms-tools-thirdparty@sha256:c9b4b871f8c5edcc588ffa7759eb709eb827713e44c003066b6436bae5899637' }"

    // Feature detection for an ordered batch of runs (one run by default): ProteomicsLFQ restricts the
    // design to the given runs and writes one feature checkpoint per run.
    input:
    tuple val(batch_id), val(metas), path(ms_files, arity: '1..*'), path(id_files, arity: '1..*')
    path(expdes)
    path(fasta, stageAs: 'database/*')
    val(feature_args)

    output:
    tuple val(batch_id), path("feature_checkpoints/*.featureParquet", arity: '1..*'), emit: checkpoint
    path "*.log", emit: log
    path "versions.yml", emit: versions

    script:
    def args = task.ext.args ?: ''
    def db_name = fasta.toString().tokenize("/")[-1]
    if (metas.size() != ms_files.size() || ms_files.size() != id_files.size()) {
        error("PROTEOMICSLFQ_DETECT ${batch_id}: ${metas.size()} runs, ${ms_files.size()} spectrum files and ${id_files.size()} identification files")
    }
    def n = ms_files.size()
    def log_file = "proteomicslfq_detect_${batch_id}.log"
    // Checkpoints record the FASTA by size and modification time. A local copy with a fixed
    // modification time gives every detect task and the combining task the same stamp, wherever
    // the database was staged (Nextflow task hashing already tracks changes of the FASTA content).
    """
    cp -L ${fasta} ${db_name}
    touch -m -d @0 ${db_name}

    ProteomicsLFQ \\
        -threads ${task.cpus} \\
        -in ${ms_files.join(' ')} \\
        -ids ${id_files.join(' ')} \\
        -design ${expdes} \\
        -fasta ${db_name} \\
        -feat_dir feature_checkpoints \\
        -detect_only \\
        ${feature_args} \\
        $args \\
        2>&1 | tee ${log_file}

    rm ${db_name}

    # Every run of the batch must have its checkpoint (detected now, or a valid one reused).
    written=\$(grep -Eo 'Feature checkpoints written to .*: [0-9]+ run\\(s\\) detected, [0-9]+ reused' ${log_file} \\
        | sed -E 's/.*: ([0-9]+) run\\(s\\) detected, ([0-9]+) reused/\\1 + \\2/' | tail -n 1)
    if [ -z "\$written" ] || [ "\$((written))" -ne ${n} ] || [ "\$(ls -d feature_checkpoints/*.featureParquet | wc -l)" -ne ${n} ]; then
        echo "ERROR: ProteomicsLFQ did not write a feature checkpoint for each of the ${n} run(s) of ${batch_id}. See ${log_file}." >&2
        exit 1
    fi

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        ProteomicsLFQ: \$(ProteomicsLFQ 2>&1 | grep -E '^Version(.*)' | sed 's/Version: //g' | cut -d ' ' -f 1)
    END_VERSIONS
    """
}
