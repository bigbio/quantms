//
// Subworkflow with functionality specific to the bigbio/quantms pipeline
//

/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    IMPORT FUNCTIONS / MODULES / SUBWORKFLOWS
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/

// Plugin function from nf-schema@2.5.1 (version specified in nextflow.config)
include { paramsSummaryMap          } from 'plugin/nf-schema'
include { completionEmail           } from '../../nf-core/utils_nfcore_pipeline'
include { completionSummary         } from '../../nf-core/utils_nfcore_pipeline'

/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    SUBWORKFLOW TO INITIALISE PIPELINE
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/


/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    SUBWORKFLOW FOR PIPELINE COMPLETION
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/

workflow PIPELINE_COMPLETION {

    take:
    email           //  string: email address
    email_on_fail   //  string: email address sent on pipeline failure
    plaintext_email // boolean: Send plain-text email instead of HTML
    outdir          //    path: Path to output directory where results will be published
    monochrome_logs // boolean: Disable ANSI colour codes in log output
    multiqc_report  //  string: Path to MultiQC report

    main:
    summary_params = paramsSummaryMap(workflow, parameters_schema: "nextflow_schema.json")
    def multiqc_reports = multiqc_report.toList()

    //
    // Completion email and summary
    //
    workflow.onComplete {
        if (email || email_on_fail) {
            completionEmail(
                summary_params,
                email,
                email_on_fail,
                plaintext_email,
                outdir,
                monochrome_logs,
                multiqc_reports.getVal(),
            )
        }

        completionSummary(monochrome_logs)
    }

    workflow.onError {
        log.error "Pipeline failed. Please refer to troubleshooting docs: https://nf-co.re/docs/usage/troubleshooting"
    }
}

/*
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
    FUNCTIONS
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~
*/
//
// Check and validate pipeline parameters
//
def validateInputParameters() {
    // Removed parameters — error loudly with migration guidance.
    // nf-schema only warns on unknown params by default, so these need an explicit check.
    if (params.containsKey('ms2features_range')) {
        error("The parameter `--ms2features_range` has been removed. Per-file Percolator (previously `independent_run`) is now the only supported topology; drop this parameter from your config.")
    }
    // OpenMS ConsensusID was removed from OpenMS (OpenMS/OpenMS#10619) and from quantms. quantms no longer
    // combines search engines: it runs either ProSE or Comet.
    def retired_consensusid = ['consensusid_algorithm', 'min_consensus_support', 'consensusid_considered_top_hits', 'consensusid_debug']
        .findAll { p -> params.containsKey(p) }
    if (retired_consensusid) {
        error("The parameter(s) ${retired_consensusid.collect { p -> "`--${p}`" }.join(', ')} have been removed together with ConsensusID (removed from OpenMS). quantms runs a single search engine (ProSE or Comet) and no longer combines search engines; drop these parameters from your config.")
    }
    // MS-GF+ and Sage were removed from quantms; these parameters only configured them.
    def retired_engine_params = ['sage_processes', 'protocol'].findAll { p -> params.containsKey(p) }
    if (retired_engine_params) {
        error("The parameter(s) ${retired_engine_params.collect { p -> "`--${p}`" }.join(', ')} have been removed together with the MS-GF+ and Sage search engines; drop these parameters from your config.")
    }

    // OpenMS finds the generated decoys by auto-detection (peptide indexing of the search engines, ProteomicsLFQ),
    // which only knows these affixes; the patterns are those of DecoyHelper in OpenMS FASTAContainer.h
    if (params.add_decoys) {
        def affixes = ['decoy', 'dec', 'reverse', 'rev', 'reversed', '__id_decoy', 'xxx', 'shuffled', 'shuffle', 'pseudo', 'random']
        def pattern = params.decoy_string_position == 'suffix' ? '(_' + affixes.join('*|_') + ')$' : '^(' + affixes.join('_*|') + '_*)'
        if (!(params.decoy_string.toString().toLowerCase() =~ pattern).find()) {
            error("OpenMS cannot detect decoys marked by the ${params.decoy_string_position} `--decoy_string ${params.decoy_string}`. It only recognises these affixes (case-insensitive): ${affixes.join(', ')}. Use one as a prefix (e.g. `DECOY_`, `rev`) or after '_' as a suffix (e.g. `_rev`).")
        }
    }

    // Batching controls: fail before any task runs
    batchControl(params, 'prose_batch_size', 'prose_batches')
    batchControl(params, 'lfq_feature_batch_size', 'lfq_feature_batches')
}

//
// A positive integer parameter, or null if unset. Command-line values arrive as strings ('--x 2' gives '2'),
// so a string of decimal digits is accepted as well. A flag given without a value (true), fractions, other
// strings and values beyond the Integer range are rejected, not coerced.
//
def positiveIntegerParam(Map p, String name) {
    def v = p[name]
    if (v == null) {
        return null
    }
    def value = null
    if (v instanceof Integer || v instanceof Long || v instanceof BigInteger) {
        value = v as BigInteger
    } else if (v instanceof CharSequence && v.toString().trim() ==~ /\+?[0-9]+/) {
        value = new BigInteger(v.toString().trim().replaceFirst(/^\+/, ''))
    }
    if (value == null || value <= 0 || value > Integer.MAX_VALUE) {
        error("`--${name}` must be a positive integer (got '${v}').")
    }
    return value as Integer
}

//
// Validated batching control from a mutually exclusive pair of optional positive-integer parameters:
// the maximum number of runs per task (size) or the number of tasks (count). Returns [size: s, count: c],
// unset parameters as null.
//
def batchControl(Map p, String size_name, String count_name) {
    def size = positiveIntegerParam(p, size_name)
    def count = positiveIntegerParam(p, count_name)
    if (size != null && count != null) {
        error("`--${size_name}` (runs per task) and `--${count_name}` (number of tasks) are mutually exclusive; set only one of them.")
    }
    return [size: size, count: count]
}

//
// Split an ordered list into consecutive batches: at most 'size' items each, or min('count', n) batches
// whose sizes differ by at most one, or one batch if both are null. Order is kept; no batch is empty.
//
def partitionIntoBatches(List items, Integer size, Integer count) {
    if (size != null && count != null) {
        error("partitionIntoBatches: give a batch size or a batch count, not both")
    }
    if ((size != null && size < 1) || (count != null && count < 1)) {
        error("partitionIntoBatches: batch size and count must be positive (got size ${size}, count ${count})")
    }
    def n = items.size()
    if (n == 0) {
        return []
    }
    if (size != null) {
        return items.collate(size).collect { b -> new ArrayList(b) }
    }
    def k = count != null ? Math.min(count, n) : 1
    def base = n.intdiv(k)
    def extra = n % k
    def batches = []
    def start = 0
    (0..<k).each { b ->
        def len = base + (b < extra ? 1 : 0)
        batches << new ArrayList(items.subList(start, start + len))
        start += len
    }
    return batches
}

//
// Batch runs [meta, ms_file, <further per-run files>...]: one group per distinct key (keyOf(meta)), runs
// sorted by mzml_id, each group split by size or count on its own (see partitionIntoBatches). Returns
// [batch_id, metas, ms_files, <further per-run file lists>...] in a deterministic order (groups ordered by
// key, batches by position). The batch id is derived from its runs only (the run id, or the first run id
// and the number of further runs), so that adding or removing runs does not rename unaffected batches.
// Within a batch the spectrum files need distinct name stems: per-run outputs are named after them.
//
def searchBatches(List runs, Closure keyOf, Integer size, Integer count) {
    def ids = runs.collect { r -> r[0].mzml_id }
    def duplicated_ids = ids.findAll { id -> ids.count(id) > 1 }.unique()
    if (duplicated_ids) {
        error("Batching: duplicated run identifiers (mzml_id): ${duplicated_ids}")
    }
    def groups = runs.groupBy { r -> keyOf.call(r[0]) }
    def keys = groups.keySet().sort { a, b -> a.toString() <=> b.toString() }
    def out = []
    keys.each { key ->
        def members = groups[key].sort { a, b -> a[0].mzml_id <=> b[0].mzml_id }
        partitionIntoBatches(members, size, count).each { batch ->
            def stems = batch.collect { r -> fileStem(r[1]) }
            def clashing = stems.findAll { s -> stems.count(s) > 1 }.unique()
            if (clashing) {
                error("Batching: runs with the same file name stem ${clashing} cannot be processed in one task; rename the files or use a batch size of 1.")
            }
            def first = batch[0][0].mzml_id
            def batch_id = batch.size() == 1 ? first : "${first}_and_${batch.size() - 1}_more"
            def columns = (1..<batch[0].size()).collect { c -> batch.collect { r -> r[c] } }
            out << ([batch_id.toString(), batch.collect { r -> r[0] }] + columns)
        }
    }
    return out
}

//
// File name without its last extension, for a Path or a path/URI string (run files are strings with --root_folder);
// the same as the baseName of the file once it is staged into a task.
//
def fileStem(f) {
    def name = f.toString().tokenize('/')[-1]
    def dot = name.lastIndexOf('.')
    return dot > 0 ? name.take(dot) : name
}

//
// Split per-run outputs of a batched task back into [meta, file] pairs: the output of run i is the file
// named stems[i] + suffix. Fails unless every run has exactly its own output.
//
def unbatchByStem(List metas, List stems, List outputs, String suffix) {
    def by_name = outputs.collectEntries { f -> [f.name, f] }
    if (by_name.size() != outputs.size() || outputs.size() != metas.size()) {
        error("Unbatching: expected ${metas.size()} distinct outputs, got ${outputs.collect { f -> f.name }}")
    }
    return [metas, stems].transpose().collect { meta, stem ->
        def f = by_name[stem + suffix]
        if (f == null) {
            error("Unbatching: no output '${stem}${suffix}' for run ${meta.mzml_id} among ${by_name.keySet()}")
        }
        [meta, f]
    }
}

//
// Validate channels from input samplesheet
//
def validateInputSamplesheet(input) {
    def (metas, fastqs) = input[1..2]

    // Check that multiple runs of the same sample are of the same datatype i.e. single-end / paired-end
    def endedness_ok = metas.collect{ meta -> meta.single_end }.unique().size == 1
    if (!endedness_ok) {
        error("Please check input samplesheet -> Multiple runs of a sample must be of the same datatype i.e. single-end or paired-end: ${metas[0].id}")
    }

    return [ metas[0], fastqs ]
}
//
// Get attribute from genome config file e.g. fasta
//
def getGenomeAttribute(attribute) {
    if (params.genomes && params.genome && params.genomes.containsKey(params.genome)) {
        if (params.genomes[ params.genome ].containsKey(attribute)) {
            return params.genomes[ params.genome ][ attribute ]
        }
    }
    return null
}

//
// Exit pipeline if incorrect --genome key provided
//
def genomeExistsError() {
    if (params.genomes && params.genome && !params.genomes.containsKey(params.genome)) {
        def error_string = "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~\n" +
            "  Genome '${params.genome}' not found in any config files provided to the pipeline.\n" +
            "  Currently, the available genome keys are:\n" +
            "  ${params.genomes.keySet().join(", ")}\n" +
            "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
        error(error_string)
    }
}
//
// Generate methods description for MultiQC
//
def toolCitationText() {
    def citation_text = [
            "Tools used in the workflow included:",
            "OpenMS (Röst et al. 2016),",
            "DIA-NN (Demichev et al. 2020),",
            "MSstats (Choi et al. 2014),",
            "Comet (Eng et al. 2013),",
            "ThermoRawFileParser (Hulstaert et al. 2020),",
            "Percolator (Käll et al. 2007),",
            "Luciphor (Fermin et al. 2017),",
            "pMultiQC (Perez-Riverol et al. 2024)",
            "."
        ].join(' ').trim()

    return citation_text
}

def toolBibliographyText() {
    def reference_text = [
            "<li>Röst HL, Sachsenberg T, Aiche S, Bielow C, Weisser H, Aicheler F, Andreotti S, Ehrlich HC, Gutenbrunner P, Kenar E, Liang X, Nahnsen S, Nilse L, Pfeuffer J, Rosenberger G, Rurik M, Schmitt U, Veit J, Walzer M, Wojnar D, Wolski WE, Schilling O, Choudhary JS, Malmström L, Aebersold R, Reinert K, Kohlbacher O. (2016). OpenMS: a flexible open-source software platform for mass spectrometry data analysis. Nature Methods, 13(9), 741–748. doi: 10.1038/nmeth.3959</li>",
            "<li>Demichev V, Messner CB, Vernardis SI, Lilley KS, Ralser M. (2020). DIA-NN: neural networks and interference correction enable deep proteome coverage in high throughput. Nature Methods, 17(1), 41-44. doi: 10.1038/s41592-019-0638-x</li>",
            "<li>Choi M, Chang CY, Clough T, Broudy D, Killeen T, MacLean B, Vitek O. (2014). MSstats: an R package for statistical analysis of quantitative mass spectrometry-based proteomic experiments. Bioinformatics, 30(17), 2524–2526. doi: 10.1093/bioinformatics/btu305</li>",
            "<li>Eng JK, Jahan TA, Hoopmann MR. (2013). Comet: an open-source MS/MS sequence database search tool. Proteomics, 13(1), 22–24. doi: 10.1002/pmic.201200439</li>",
            "<li>Hulstaert N, Shofstahl J, Sachsenberg T, Walzer M, Barsnes H, Martens L, Perez-Riverol Y. (2020). ThermoRawFileParser: Modular, Scalable, and Cross-Platform RAW File Conversion. Journal of Proteome Research, 19(1), 537-542. doi: 10.1021/acs.jproteome.9b00328</li>",
            "<li>Käll L, Canterbury JD, Weston J, Noble WS, MacCoss MJ. (2007). Semi-supervised learning for peptide identification from shotgun proteomics datasets. Nature Methods, 4(11), 923-925. doi: 10.1038/nmeth1113</li>",
            "<li>Fermin D, Walmsley SJ, Gingras AC, Choi H, Nesvizhskii AI. (2017). LuciPHOr2: site prediction of generic post-translational modifications from tandem mass spectrometry data. Bioinformatics, 33(19), 2926-2933. doi: 10.1093/bioinformatics/btx401</li>",
            "<li>Perez-Riverol Y, Moreno P, da Veiga Leprevost F, Csordas A, Bai J, Carver J, Hewapathirana S, Kundu DJ, Inuganti A, Griss J, Mayer G, Eisenacher M, Pérez E, Uszkoreit J, Pfeuffer J, Sachsenberg T, Yilmaz S, Tiwary S, Cox J, Audain E, Walzer M, Jarnuczak AF, Ternent T, Brazma A, Vizcaíno JA. (2024). pMultiQC: a comprehensive tool for quality control of proteomics data. Nature Methods, 21(1), 1-2. doi: 10.1038/s41592-023-02125-1</li>"
        ].join(' ').trim()

    return reference_text
}

def methodsDescriptionText(mqc_methods_yaml) {
    // Convert  to a named map so can be used as with familiar NXF ${workflow} variable syntax in the MultiQC YML file
    def meta = [:]
    meta.workflow = workflow.toMap()
    meta["manifest_map"] = workflow.manifest.toMap()

    // Pipeline DOI
    if (meta.manifest_map.doi) {
        // Using a loop to handle multiple DOIs
        // Removing `https://doi.org/` to handle pipelines using DOIs vs DOI resolvers
        // Removing ` ` since the manifest.doi is a string and not a proper list
        def temp_doi_ref = ""
        def manifest_doi = meta.manifest_map.doi.tokenize(",")
        manifest_doi.each { doi_ref ->
            temp_doi_ref += "(doi: <a href=\'https://doi.org/${doi_ref.replace("https://doi.org/", "").replace(" ", "")}\'>${doi_ref.replace("https://doi.org/", "").replace(" ", "")}</a>), "
        }
        meta["doi_text"] = temp_doi_ref.substring(0, temp_doi_ref.length() - 2)
    } else meta["doi_text"] = ""
    meta["nodoi_text"] = meta.manifest_map.doi ? "" : "<li>If available, make sure to update the text to include the Zenodo DOI of version of the pipeline used. </li>"

    // Tool references
    meta["tool_citations"] = ""
    meta["tool_bibliography"] = ""

    // Tool citations and bibliography
    meta["tool_citations"] = toolCitationText().replaceAll(", \\.", ".").replaceAll("\\. \\.", ".").replaceAll(", \\.", ".")
    meta["tool_bibliography"] = toolBibliographyText()


    def methods_text = mqc_methods_yaml.text

    def engine =  new groovy.text.SimpleTemplateEngine()
    def description_html = engine.createTemplate(methods_text).make(meta)

    return description_html.toString()
}
