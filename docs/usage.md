# bigbio/quantms: Usage

## :warning: Please read this documentation on the nf-core website: [https://nf-co.re/quantms/usage](https://nf-co.re/quantms/usage)

> _Documentation of pipeline parameters is generated automatically from the pipeline schema and can no longer be found in markdown files._

## Introduction

## Running the pipeline

The typical command for running the pipeline is as follows:

```bash
nextflow run bigbio/quantms --input '/url/path/to/your/experiment_design.sdrf.tsv' --database '/url/path/to/your/proteindatabase.fasta' --outdir './results' -profile docker
```

The input file must be in [Sample-to-data-relationship format (SDRF)](https://pubs.acs.org/doi/abs/10.1021/acs.jproteome.0c00376) and can have `.sdrf`, `.tsv`, or `.csv` file extensions.

### Independent LFQ groups

Use `--lfq_group_by 'comment[instrument],comment[gradient duration]'` when a complete LFQ SDRF contains acquisitions that must be quantified separately. The named columns must exist and contain a value for every run. The default is a single LFQ analysis, as before.

All runs are retained. The pipeline creates an OpenMS design and an SDRF for each combination of grouping values, then performs alignment, linking, protein inference and quantification independently within that group. A fractionated sample cannot cross groups. Missing runs or conflicting group assignments are errors. The original SDRF is not modified; condition and biological-replicate annotations are preserved in the generated files. Choose columns from the experimental design, not from the observed quantification results.

Search and rescoring remain per run and precede grouping. They can be reused with `-resume` when their inputs and settings are unchanged. Each group's QPX retains the original project accession and has a distinct output prefix. Groups are separate analyses, not extra independent studies or biological replicates; cross-group feature matching is not performed.

### Search modifications from SDRF

Fixed modifications are read exclusively from the SDRF modification annotations. If the parsed `FixedModifications` value is empty, quantms preserves an empty fixed-modification set instead of rejecting the input or adding a default modification such as Carbamidomethyl (C). Annotate modifications according to the experimental protocol; a modification that is variable must not be declared fixed just to make the input pass validation.

Variable modifications are read from the SDRF when present. If the parsed variable-modification set is empty or contains only whitespace, quantms uses `--variable_mods`, whose default is `Oxidation (M)`. Leading and trailing whitespace is removed from the selected SDRF or fallback value before validation; a whitespace-only fallback is treated as an empty set. An empty fixed-modification set with a nonempty variable-modification set is supported with ProSE and Comet.

For a search without either fixed or variable modifications, set `variable_mods` to an empty string.

### Comet fragment binning

Comet scores spectra using fixed-width fragment bins. Its native `fragment_bin_tol` is a **full bin width in Da**, not a ppm matching window. OpenMS `CometAdapter -fragment_mass_tolerance` takes **half** that width. quantms exposes the native width as `--comet_fragment_bin_tol` and divides it by two when calling the adapter.

For ppm fragment tolerances without Comet-specific settings, quantms guesses the binning from the ppm value and logs a warning: below 50 ppm it uses a 0.03 Da full bin with offset 0 and `high_res`; from 50 ppm it uses a 1.0005 Da full bin with offset 0.4 and `low_res`. This guess is **not an equivalent conversion from ppm**. To choose the binning yourself, set all three Comet options: `--comet_fragment_bin_tol`, `--comet_fragment_bin_offset`, and `--comet_instrument`. For example, `--comet_fragment_bin_tol 0.03 --comet_fragment_bin_offset 0 --comet_instrument high_res` uses a 0.03 Da full bin, passing 0.015 Da to OpenMS. Select the settings based on the acquisition and the intended Comet search protocol.

Without Comet-specific bin settings, a Da SDRF tolerance keeps its existing interpretation as the adapter's half width, including the existing offset and instrument defaults. Supplying an explicit width or offset requires both values and an instrument mode. Width must be finite and at least 0.01 Da (also checked for the inherited Da path, so input tolerances below 0.005 Da are rejected); offset must be finite and between 0 and 1. An explicit offset of zero is preserved.

For projects with mixed acquisition settings, use `ext.comet_fragment_bin_tol`, `ext.comet_fragment_bin_offset`, and `ext.comet_instrument` closures under `process.withName: 'COMET'`. These override the corresponding global settings. For the instrument mode, `params.instrument` is a final compatibility fallback; `comet_instrument` or its per-run override takes precedence. Use verified run identifiers rather than inferring resolution from the ppm value:

```groovy
process {
    withName: 'COMET' {
        ext.comet_fragment_bin_tol = { meta.mzml_id == 'verified_high_res_run' ? 0.03 : null }
        ext.comet_fragment_bin_offset = { meta.mzml_id == 'verified_high_res_run' ? 0.0 : null }
        ext.comet_instrument = { meta.mzml_id == 'verified_high_res_run' ? 'high_res' : null }
    }
}
```

Keep global Comet-specific options unset when unlisted runs should keep their automatic settings. Do not additionally override these options through `ext.args` or a Comet parameter file: those adapter options can take precedence over quantms' reported settings.

The original SDRF value and unit are never changed. Other engines and rescoring continue to receive their original metadata. The Nextflow log records the run ID, input tolerance, full width, adapter half width, offset, instrument mode, and whether settings were explicit, derived from Da input (which may itself come from the configured fallback), or guessed from ppm. These details are logged at DEBUG level, so they appear in `.nextflow.log` but not on the console; errors remain visible.

See the [Comet parameter documentation](https://uwpr.github.io/Comet/parameters/parameters_202602/fragment_bin_tol.html) and [OpenMS adapter documentation](https://openms.de/documentation/html/TOPP_CometAdapter.html).

### Fragment tolerance for MS2-based rescoring

`MSRESCORE_FEATURES` passes the SDRF fragment mass tolerance value and unit together to quantms-rescoring. A value such as `20 ppm` remains `20 ppm`; it is not replaced with the configured Da fallback. Unit spelling is normalized to `Da` or `ppm` without changing the numeric value.

The module uses `--ms2features_tolerance` and `--ms2features_tolerance_unit` only when both SDRF tolerance fields are absent. If only one field is missing, or the unit is unsupported, it stops with an error instead of combining SDRF and fallback values.

MS2PIP with ppm requires MS2PIP 4.2 or newer, which the default quantms-rescoring `0.0.26` container provides. AlphaPeptDeep supports both Da and ppm.

### Supported file formats

The pipeline supports the following mass spectrometry data file formats:

- **`.raw`** - Thermo RAW files (read directly by OpenMS; converted to mzML with ThermoRawFileParser only when `--convert_raw` is set)
- **`.mzML`** - Open standard mzML files
- **`.d`** - Bruker timsTOF directories (read directly by OpenMS; converted to mzML only when `--convert_dotd` is set)

Compressed variants are supported for `.raw`, `.mzML`, and `.d` formats:

- `.gz` (gzip compressed)
- `.tar` (tar archive)
- `.tar.gz` or `.tgz` (tar gzip compressed)
- `.zip` (zip compressed)

Thermo `.raw` files and Bruker `.d` directories are read natively by the OpenMS tools of the pipeline container (ProSE, Comet
and ProteomicsLFQ) without an mzML conversion step. Thermo support uses the vendor RawFileReader libraries bundled in the OpenMS
image, Bruker timsTOF (TDF) support uses OpenTIMS with OpenMS' open-source m/z (temperature-corrected `MzCalibration` table) and ion
mobility (1/K0) calibration, so no proprietary Bruker SDK is needed (amd64 and arm64). OpenMS warns if a `.d` file has no usable
calibration table and a linear m/z approximation is used instead. Only TDF-based `.d`
directories (`analysis.tdf`/`analysis.tdf_bin`) are supported (natively and by `--convert_dotd`); TSF and BAF `.d` data are not. Steps that still require mzML (PSM cleaning,
OpenMS peak picking, MS²/DeepLC feature generation, PTM localization with onsite and isobaric (TMT/iTRAQ) quantification) stop
with an explicit error when given an unconverted vendor file; set `--convert_raw` (and/or `--convert_dotd`) for those analyses.

In the respective "comment[file uri]" or "Spectra_Filepath" columns, the mass spectra files to be processed have to be listed. URIs are possible,
and the root folder as well as the file endings can be changed in the options in case of previously downloaded, moved or converted experiments.

This will launch the pipeline with the `docker` configuration profile. See below for more information about profiles.

Note that the pipeline will create the following files in your working directory:

```bash
work                # Directory containing the nextflow working files
<OUTDIR>            # Finished results in specified location (defined with --outdir)
.nextflow_log       # Log file from Nextflow
# Other nextflow hidden files, eg. history of pipeline runs and old logs.
```

If you wish to repeatedly use the same parameters for multiple runs, rather than specifying each flag in the command, you can specify these in a params file.

Pipeline settings can be provided in a `yaml` or `json` file via `-params-file <file>`.

> [!WARNING]
> Do not use `-c <file>` to specify parameters as this will result in errors. Custom config files specified with `-c` must only be used for [tuning process resource specifications](https://nf-co.re/docs/usage/configuration#tuning-workflow-resources), other infrastructural tweaks (such as output directories), or module arguments (args).

The above pipeline run specified with a params file in yaml format:

```bash
nextflow run bigbio/quantms -profile docker -params-file params.yaml
```

with:

```yaml title="params.yaml"
input: './samplesheet.csv'
outdir: './results/'
genome: 'GRCh37'
<...>
```

You can also generate such `YAML`/`JSON` files via [nf-core/launch](https://nf-co.re/launch).

### Updating the pipeline

When you run the above command, Nextflow automatically pulls the pipeline code from GitHub and stores it as a cached version. When running the pipeline after this, it will always use the cached version if available - even if the pipeline has been updated since. To make sure that you're running the latest version of the pipeline, make sure that you regularly update the cached version of the pipeline:

```bash
nextflow pull bigbio/quantms
```

## Search engines and rescoring

The default search engine is [ProSE](https://openms.de), the OpenMS search engine (`--search_engines prose`). ProSE generates
its own decoys when the database has none, rescores its PSMs with its in-process Percolator (`-Search:rescore true`, no external percolator
binary), so no separate PSM rescoring step is run for it. ProSE writes its identifications directly as `.idparquet` (`-out`, OpenMS/OpenMS#10450).
The pipeline fails if ProSE did not report an internal rescoring (e.g. too few PSMs or no decoys).
Before rescoring, ProSE adds PeptDeep (AlphaPeptDeep ONNX models, run with ONNX Runtime) predicted fragment intensity and retention
time features to every PSM (`--prose_peptdeep`, default `true`; instrument class `--prose_peptdeep_instrument`, collision energy is
calibrated from the data). The pipeline fails if the OpenMS image lacks ONNX support or the models, or if no predicted features were
added; `--prose_peptdeep false` explicitly rescores without predicted features. ProSE cannot be combined
with other search engines, `--ms2features_enable` or `--psm_clean`. ProSE applies `--run_fdr_cutoff` per run to its Percolator q-values (must be > 0;
use `1.0` to keep all PSMs), supports only `--fdr_level psm_level_fdrs`, and recognises existing decoys with the `--decoy_string`
marker as prefix or suffix.

### ProSE batching

ProSE searches all runs of a task against one fragment index, which it builds once per task. By default, quantms puts all runs
with the same search settings (enzyme, precursor and fragment tolerances and their units, fixed and variable modifications, as
given per run in the SDRF; all other search parameters are pipeline-wide) into one ProSE task, so the index is built once per
settings group. Runs with different settings are always searched in separate tasks. Within a group, runs are sorted by name and can
be split with either (not both):

- `--prose_batch_size 4`: at most 4 runs per task;
- `--prose_batches 8`: 8 tasks of (nearly) equal size per settings group (one run per task for groups with fewer runs).

Batching does not change the statistics: ProSE rescores and FDR-filters every run on its own, quantms disables ProSE's protein
FDR (protein inference and FDR are done experiment-wide by ProteomicsLFQ) and does not merge the outputs. The task fails if
Percolator could not rescore a run on its own (ProSE would then transfer a model from, or pool with, the other runs of the task),
and it checks that every run's `.idparquet` is Percolator-rescored and, with `--prose_peptdeep`, has PeptDeep predicted features.
Larger tasks need fewer index builds but hold the spectra of all their runs in memory and need more time per task; a task is
also the unit of retry and of `-resume`, so adding, removing or changing a run re-searches its whole task. For many or large runs,
set `--prose_batch_size` (or `--prose_batches`) so that a task fits the memory and time limits of `process_medium` (or your
`withName: '.*:PROSE'` resources).

Comet remains available (`--search_engines comet`); ProSE and Comet cannot be combined. MS-GF+ and Sage have been removed. Comet PSMs are
rescored with OpenMS PercolatorAdapter in-process (no external percolator binary). Peptide- or protein-level Percolator FDRs
(`--fdr_level` other than `psm_level_fdrs`) are not supported in-process and still use the external percolator binary.

## Distributed feature finding (DDA-LFQ)

With `--quantification_method feature_intensity` (default), ProteomicsLFQ feature detection runs as one task per run
(`ProteomicsLFQ -detect_only -feat_dir`) producing a `.featureParquet` feature checkpoint per run. A final ProteomicsLFQ task combines
the checkpoints (`-feat_dir`) and performs alignment, linking, protein inference, FDR filtering and quantification. This spreads the
memory- and time-intensive feature detection across nodes and, together with `-resume`, means that changing only inference, FDR or
protein quantification parameters re-runs only the final task. Set `--lfq_distributed_featurefinding false` to run ProteomicsLFQ as
a single task over all runs.

To reduce the number of tasks (scheduling and container startup overhead), detection can be batched with either (not both)
`--lfq_feature_batch_size 4` (at most 4 runs per task, runs sorted by name) or `--lfq_feature_batches N` (N tasks of nearly equal
size). Each batch still writes one checkpoint per run and the final task is unchanged, so the quantities do not depend on the
batching. A batch is the unit of retry and of `-resume`: changing a run's input re-detects its whole batch, and changing the batch
composition (e.g. adding runs) re-runs the batches that changed. Without batching, detection of a run starts as soon as its
identifications are ready; with batching, detection starts once all runs are identified.

With `--lfq_group_by`, each run is detected with the design of its LFQ group, and each group has its own final task that
combines only that group's checkpoints. Batches never mix groups: `--lfq_feature_batch_size` and `--lfq_feature_batches` apply
to each group separately.

## Migration Guide

### Migrating from luciphor*\* to onsite*\* parameters (Version 1.7.0)

Starting with version 1.7.0, luciphor-specific parameters have been replaced with the unified `onsite_*` parameter naming scheme. The new onsite module supports multiple PTM localization algorithms (AScore, PhosphoRS, and LucXor).

#### Onsite Parameters

| Parameter                         | Default    | Description                                                                                           |
| --------------------------------- | ---------- | ----------------------------------------------------------------------------------------------------- |
| `onsite_algorithm`                | `'lucxor'` | PTM localization algorithm: `'ascore'`, `'phosphors'`, or `'lucxor'`                                  |
| `onsite_fragment_method`          | `'CID'`    | Fragmentation method: `'CID'` or `'HCD'`                                                              |
| `onsite_fragment_tolerance`       | `0.5`      | Fragment mass tolerance                                                                               |
| `onsite_fragment_error_units`     | `'Da'`     | Fragment error units: `'Da'` or `'ppm'`                                                               |
| `onsite_add_decoys`               | `false`    | Add decoy modifications for validation                                                                |
| `onsite_neutral_losses`           | `null`     | List of neutral losses to consider for modification localization (replaces `luciphor_neutral_losses`) |
| `onsite_decoy_mass`               | `null`     | Mass to add to an amino acid to make it a decoy (replaces `luciphor_decoy_mass`)                      |
| `onsite_decoy_neutral_losses`     | `null`     | List of neutral losses for decoy sequences (replaces `luciphor_decoy_neutral_losses`)                 |
| `onsite_threads`                  | `1`        | Number of threads for onsite processing                                                               |
| `onsite_rt_tolerance`             | `0.01`     | RT tolerance for PTM localization                                                                     |
| `onsite_modeling_score_threshold` | `0.95`     | Modeling score threshold for LucXor model training                                                    |
| `onsite_scoring_threshold`        | `0.0`      | Scoring threshold for PTM localization                                                                |
| `onsite_target_modifications`     | `null`     | Comma-separated list of target modifications to search for (defaults to `mod_localization` value)     |
| `onsite_min_num_psms_model`       | `5`        | Minimum number of high-scoring PSMs for lucxor model training                                         |
| `onsite_disable_split_by_charge`  | `false`    | Disable splitting PSMs by charge state for lucxor                                                     |
| `onsite_compute_all_scores`       | `false`    | Compute all scores for all candidate sites                                                            |

**Note:** The old `luciphor_*` parameters are no longer supported. Update your configuration files to use the `onsite_*` parameters above. The default algorithm is `'lucxor'`, which provides the same functionality as the previous luciphor module.

### Reproducibility

It is a good idea to specify the pipeline version when running the pipeline on your data. This ensures that a specific version of the pipeline code and software are used when you run your pipeline. If you keep using the same tag, you'll be running the same version of the pipeline, even if there have been changes to the code since.

First, go to the [bigbio/quantms releases page](https://github.com/bigbio/quantms/releases) and find the latest pipeline version - numeric only (eg. `1.3.1`). Then specify this when running the pipeline with `-r` (one hyphen) - eg. `-r 1.3.1`. Of course, you can switch to another version by changing the number after the `-r` flag.

This version number will be logged in reports when you run the pipeline, so that you'll know what you used when you look back in the future. For example, at the bottom of the MultiQC reports.

To further assist in reproducibility, you can use share and reuse [parameter files](#running-the-pipeline) to repeat pipeline runs with the same settings without having to write out a command with every single parameter.

> [!TIP]
> If you wish to share such profile (such as upload as supplementary material for academic publications), make sure to NOT include cluster specific paths to files, nor institutional specific profiles.

## Core Nextflow arguments

> [!NOTE]
> These options are part of Nextflow and use a _single_ hyphen (pipeline parameters use a double-hyphen)

### `-profile`

Use this parameter to choose a configuration profile. Profiles can give configuration presets for different compute environments.

Several generic profiles are bundled with the pipeline which instruct the pipeline to use software packaged using different methods (Docker, Singularity, Podman, Shifter, Charliecloud, Apptainer, Conda) - see below.

> [!IMPORTANT]
> We highly recommend the use of Docker or Singularity containers for full pipeline reproducibility, however when this is not possible, Conda is also supported.

The pipeline also dynamically loads configurations from [https://github.com/nf-core/configs](https://github.com/nf-core/configs) when it runs, making multiple config profiles for various institutional clusters available at run time. For more information and to see if your system is available in these configs please see the [nf-core/configs documentation](https://github.com/nf-core/configs#documentation).

Note that multiple profiles can be loaded, for example: `-profile test,docker` - the order of arguments is important!
They are loaded in sequence, so later profiles can overwrite earlier profiles.

If `-profile` is not specified, the pipeline will run locally and expect all software to be installed and available on the `PATH`. This is _not_ recommended, since it can lead to different results on different machines dependent on the computer enviroment.

- `test`
  - A profile with a complete configuration for automated testing
  - Includes links to test data so needs no other parameters
- `docker`
  - A generic configuration profile to be used with [Docker](https://docker.com/)
- `singularity`
  - A generic configuration profile to be used with [Singularity](https://sylabs.io/docs/)
- `podman`
  - A generic configuration profile to be used with [Podman](https://podman.io/)
- `shifter`
  - A generic configuration profile to be used with [Shifter](https://nersc.gitlab.io/development/shifter/how-to-use/)
- `charliecloud`
  - A generic configuration profile to be used with [Charliecloud](https://charliecloud.io/)
- `apptainer`
  - A generic configuration profile to be used with [Apptainer](https://apptainer.org/)
- `wave`
  - A generic configuration profile to enable [Wave](https://seqera.io/wave/) containers. Use together with one of the above (requires Nextflow ` 24.03.0-edge` or later).
- `conda`
  - A generic configuration profile to be used with [Conda](https://conda.io/docs/). Please only use Conda as a last resort i.e. when it's not possible to run the pipeline with Docker, Singularity, Podman, Shifter, Charliecloud, or Apptainer.

### `-resume`

Specify this when restarting a pipeline. Nextflow will use cached results from any pipeline steps where the inputs are the same, continuing from where it got to previously. For input to be considered the same, not only the names must be identical but the files' contents as well. For more info about this parameter, see [this blog post](https://www.nextflow.io/blog/2019/demystifying-nextflow-resume.html).

You can also supply a run name to resume a specific run: `-resume [run-name]`. Use the `nextflow log` command to show previous run names.

### `-c`

Specify the path to a specific config file (this is a core Nextflow command). See the [nf-core website documentation](https://nf-co.re/usage/configuration) for more information.

## Custom configuration

### Resource requests

Each step in the pipeline has a default set of requirements for number of CPUs, memory and time. For most of the steps in the pipeline, if the job exits with an error code of `143` (exceeded requested resources) it will automatically resubmit with higher requests (2 x original, then 3 x original). If it still fails after three times then the pipeline is stopped.

Whilst the default requirements set within the pipeline will hopefully work for most people and with most input data, you may find that you want to customise the compute resources that the pipeline requests. Each step in the pipeline has a default set of requirements for number of CPUs, memory and time. For most of the steps in the pipeline, if the job exits with any of the error codes specified [here](https://github.com/nf-core/rnaseq/blob/4c27ef5610c87db00c3c5a3eed10b1d161abf575/conf/base.config#L18) it will automatically be resubmitted with higher requests (2 x original, then 3 x original). If it still fails after the third attempt then the pipeline execution is stopped.

For example, if the nf-core/rnaseq pipeline is failing after multiple re-submissions of the `STAR_ALIGN` process due to an exit code of `137` this would indicate that there is an out of memory issue:

```console
[62/149eb0] NOTE: Process `NFCORE_RNASEQ:RNASEQ:ALIGN_STAR:STAR_ALIGN (WT_REP1)` terminated with an error exit status (137) -- Execution is retried (1)
Error executing process > 'NFCORE_RNASEQ:RNASEQ:ALIGN_STAR:STAR_ALIGN (WT_REP1)'

Caused by:
    Process `NFCORE_RNASEQ:RNASEQ:ALIGN_STAR:STAR_ALIGN (WT_REP1)` terminated with an error exit status (137)

Command executed:
    STAR \
        --genomeDir star \
        --readFilesIn WT_REP1_trimmed.fq.gz  \
        --runThreadN 2 \
        --outFileNamePrefix WT_REP1. \
        <TRUNCATED>

Command exit status:
    137

Command output:
    (empty)

Command error:
    .command.sh: line 9:  30 Killed    STAR --genomeDir star --readFilesIn WT_REP1_trimmed.fq.gz --runThreadN 2 --outFileNamePrefix WT_REP1. <TRUNCATED>
Work dir:
    /home/pipelinetest/work/9d/172ca5881234073e8d76f2a19c88fb

Tip: you can replicate the issue by changing to the process work dir and entering the command `bash .command.run`
```

#### For beginners

A first step to bypass this error, you could try to increase the amount of CPUs, memory, and time for the whole pipeline. Therefor you can try to increase the resource for the parameters `--max_cpus`, `--max_memory`, and `--max_time`. Based on the error above, you have to increase the amount of memory. Therefore you can go to the [parameter documentation of rnaseq](https://nf-co.re/rnaseq/3.9/parameters) and scroll down to the `show hidden parameter` button to get the default value for `--max_memory`. In this case 128GB, you than can try to run your pipeline again with `--max_memory 200GB -resume` to skip all process, that were already calculated. If you can not increase the resource of the complete pipeline, you can try to adapt the resource for a single process as mentioned below.

#### Advanced option on process level

To bypass this error you would need to find exactly which resources are set by the `STAR_ALIGN` process. The quickest way is to search for `process STAR_ALIGN` in the [nf-core/rnaseq Github repo](https://github.com/nf-core/rnaseq/search?q=process+STAR_ALIGN).
We have standardised the structure of Nextflow DSL2 pipelines such that all module files will be present in the `modules/` directory and so, based on the search results, the file we want is `modules/nf-core/star/align/main.nf`.
If you click on the link to that file you will notice that there is a `label` directive at the top of the module that is set to [`label process_high`](https://github.com/nf-core/rnaseq/blob/4c27ef5610c87db00c3c5a3eed10b1d161abf575/modules/nf-core/software/star/align/main.nf#L9).
The [Nextflow `label`](https://www.nextflow.io/docs/latest/process.html#label) directive allows us to organise workflow processes in separate groups which can be referenced in a configuration file to select and configure subset of processes having similar computing requirements.
The default values for the `process_high` label are set in the pipeline's [`base.config`](https://github.com/nf-core/rnaseq/blob/4c27ef5610c87db00c3c5a3eed10b1d161abf575/conf/base.config#L33-L37) which in this case is defined as 72GB.
Providing you haven't set any other standard nf-core parameters to **cap** the [maximum resources](https://nf-co.re/usage/configuration#max-resources) used by the pipeline then we can try and bypass the `STAR_ALIGN` process failure by creating a custom config file that sets at least 72GB of memory, in this case increased to 100GB.
The custom config below can then be provided to the pipeline via the [`-c`](#-c) parameter as highlighted in previous sections.

```nextflow
process {
    withName: 'NFCORE_RNASEQ:RNASEQ:ALIGN_STAR:STAR_ALIGN' {
        memory = 100.GB
    }
}
```

> **NB:** We specify the full process name i.e. `NFCORE_RNASEQ:RNASEQ:ALIGN_STAR:STAR_ALIGN` in the config file because this takes priority over the short name (`STAR_ALIGN`) and allows existing configuration using the full process name to be correctly overridden.
>
> If you get a warning suggesting that the process selector isn't recognised check that the process name has been specified correctly.

### Updating containers (advanced users)

The [Nextflow DSL2](https://www.nextflow.io/docs/latest/dsl2.html) implementation of this pipeline uses one container per process which makes it much easier to maintain and update software dependencies. If for some reason you need to use a different version of a particular tool with the pipeline then you just need to identify the `process` name and override the Nextflow `container` definition for that process using the `withName` declaration. For example, in the [nf-core/viralrecon](https://nf-co.re/viralrecon) pipeline a tool called [Pangolin](https://github.com/cov-lineages/pangolin) has been used during the COVID-19 pandemic to assign lineages to SARS-CoV-2 genome sequenced samples. Given that the lineage assignments change quite frequently it doesn't make sense to re-release the nf-core/viralrecon everytime a new version of Pangolin has been released. However, you can override the default container used by the pipeline by creating a custom config file and passing it as a command-line argument via `-c custom.config`.

1. Check the default version used by the pipeline in the module file for [Pangolin](https://github.com/nf-core/viralrecon/blob/a85d5969f9025409e3618d6c280ef15ce417df65/modules/nf-core/software/pangolin/main.nf#L14-L19)
2. Find the latest version of the Biocontainer available on [Quay.io](https://quay.io/repository/biocontainers/pangolin?tag=latest&tab=tags)
3. Create the custom config accordingly:

- For Docker:

```nextflow
process {
    withName: PANGOLIN {
        container = 'biocontainers/pangolin:3.0.5--pyhdfd78af_0'
    }
}
```

- For Singularity:

```nextflow
process {
    withName: PANGOLIN {
        container = 'https://depot.galaxyproject.org/singularity/pangolin:3.0.5--pyhdfd78af_0'
    }
}
```

- For Conda:

```nextflow
process {
    withName: PANGOLIN {
        conda = 'bioconda::pangolin=3.0.5'
    }
}
```

> **NB:** If you wish to periodically update individual tool-specific results (e.g. Pangolin) generated by the pipeline then you must ensure to keep the `work/` directory otherwise the `-resume` ability of the pipeline will be compromised and it will restart from scratch.

### nf-core/configs

In most cases, you will only need to create a custom config as a one-off but if you and others within your organisation are likely to be running nf-core pipelines regularly and need to use the same settings regularly it may be a good idea to request that your custom config file is uploaded to the `nf-core/configs` git repository. Before you do this please can you test that the config file works with your pipeline of choice using the `-c` parameter. You can then create a pull request to the `nf-core/configs` repository with the addition of your config file, associated documentation file (see examples in [`nf-core/configs/docs`](https://github.com/nf-core/configs/tree/master/docs)), and amending [`nfcore_custom.config`](https://github.com/nf-core/configs/blob/master/nfcore_custom.config) to include your custom profile.

See the main [Nextflow documentation](https://www.nextflow.io/docs/latest/config.html) for more information about creating your own configuration files.

If you have any questions or issues please send us a message on [Slack](https://nf-co.re/join/slack) on the [`#configs` channel](https://nfcore.slack.com/channels/configs).

## Azure Resource Requests

To be used with the `azurebatch` profile by specifying the `-profile azurebatch`.
We recommend providing a compute `params.vm_type` of `Standard_D16_v3` VMs by default but these options can be changed if required.

Note that the choice of VM size depends on your quota and the overall workload during the analysis.
For a thorough list, please refer the [Azure Sizes for virtual machines in Azure](https://docs.microsoft.com/en-us/azure/virtual-machines/sizes).

## Running in the background

Nextflow handles job submissions and supervises the running jobs. The Nextflow process must run until the pipeline is finished.

The Nextflow `-bg` flag launches Nextflow in the background, detached from your terminal so that the workflow does not stop if you log out of your session. The logs are saved to a file.

Alternatively, you can use `screen` / `tmux` or similar tool to create a detached session which you can log back into at a later time.
Some HPC setups also allow you to run nextflow within a cluster job submitted your job scheduler (from where it submits more jobs).

## Nextflow memory requirements

In some cases, the Nextflow Java virtual machines can start to request a large amount of memory.
We recommend adding the following line to your environment to limit this (typically in `~/.bashrc` or `~./bash_profile`):

```bash
NXF_OPTS='-Xms1g -Xmx4g'
```
