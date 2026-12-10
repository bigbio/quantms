# CI RAW fixture sample sheets

These copy the [phospho](https://github.com/bigbio/quantms-test-datasets/blob/quantms/testdata/lfq_ci_phospho/test_phospho.sdrf) and [TMT](https://github.com/bigbio/quantms-test-datasets/blob/quantms/testdata/tmt_ci/PXD000001.sdrf.tsv) CI sample sheets, changing only the RAW file URLs to use the [`ci-raw-v1` release](https://github.com/bigbio/quantms-test-datasets/releases/tag/ci-raw-v1). Each RAW is a separate asset: Nextflow stages only the files named by the selected profile. The phospho profiles use two RAWs from PXD007058; the TMT, TMT correction, AlphaPeptDeep and MS2PIP profiles share one RAW from PXD000001.

Keep the RAW basenames and experimental metadata unchanged when updating the asset URLs. The full-size test profiles are not affected.

## Label-free HYE slice (`test_lfq`)

`PXD028735_HYE_rt4000-4120s.sdrf.tsv` describes six mzML slices in [`testdata/lfq_ci_hye`](https://github.com/bigbio/quantms-test-datasets/tree/quantms/testdata/lfq_ci_hye) of bigbio/quantms-test-datasets. They come from the ProteoBench Module 2 runs (Q Exactive HF-X, DDA) of PRIDE PXD028735 (Van Puyvelde et al., doi:10.1038/s41597-022-01216-6). Condition A is 65% human, 30% yeast and 5% E. coli digest. Condition B is 65% human, 15% yeast and 20% E. coli. The expected log2 A/B is 0 for human, +1 for yeast and -2 for E. coli. Each slice is the same 2-minute window, 4000-4120 s, of one run, cut with `FileFilter -rt 4000:4120 -rt_block_mode extend_to_preserve_full_cycle -peak_options:remove_chromatograms`. That gives about 2300 MS2 spectra per run, enough for ProSE's per-run Percolator rescoring. That folder also has the ProteoBench human/yeast/E. coli FASTA and a README on how the slices were cut.
