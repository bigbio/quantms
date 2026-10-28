process PROTEOMICSLFQ_DETECT {
    tag "$meta.mzml_id"
    label 'process_medium'
    label 'openms'

    container "${ workflow.containerEngine == 'singularity' && !task.ext.singularity_pull_docker_container ?
        'oras://ghcr.io/openms/openms-tools-thirdparty-sif@sha256:0cdb19e52d3ff534390ffdedcb19c242fe30ae3b3dcd0e47c1ca1788030a8cac' :
        'ghcr.io/openms/openms-tools-thirdparty@sha256:c9b4b871f8c5edcc588ffa7759eb709eb827713e44c003066b6436bae5899637' }"

    input:
    tuple val(meta), path(ms_file), path(id_file)
    path(expdes)
    path(fasta, stageAs: 'database/*')
    val(feature_args)

    output:
    tuple val(meta), path("feature_checkpoints/*.featureParquet"), emit: checkpoint
    path "*.log", emit: log
    path "versions.yml", emit: versions

    script:
    def args = task.ext.args ?: ''
    def db_name = fasta.toString().tokenize("/")[-1]
    // Checkpoints record the FASTA by size and modification time. A local copy with a fixed
    // modification time gives every detect task and the combining task the same stamp, wherever
    // the database was staged (Nextflow task hashing already tracks changes of the FASTA content).
    """
    cp -L ${fasta} ${db_name}
    touch -m -d @0 ${db_name}

    ProteomicsLFQ \\
        -threads ${task.cpus} \\
        -in ${ms_file} \\
        -ids ${id_file} \\
        -design ${expdes} \\
        -fasta ${db_name} \\
        -feat_dir feature_checkpoints \\
        -detect_only \\
        ${feature_args} \\
        $args \\
        2>&1 | tee ${ms_file.baseName}_proteomicslfq_detect.log

    rm ${db_name}

    cat <<-END_VERSIONS > versions.yml
    "${task.process}":
        ProteomicsLFQ: \$(ProteomicsLFQ 2>&1 | grep -E '^Version(.*)' | sed 's/Version: //g' | cut -d ' ' -f 1)
    END_VERSIONS
    """
}
