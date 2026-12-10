# CI RAW fixture sample sheets

These copy the [phospho](https://github.com/bigbio/quantms-test-datasets/blob/quantms/testdata/lfq_ci_phospho/test_phospho.sdrf) and [TMT](https://github.com/bigbio/quantms-test-datasets/blob/quantms/testdata/tmt_ci/PXD000001.sdrf.tsv) CI sample sheets, changing only the RAW file URLs to use the [`ci-raw-v1` release](https://github.com/bigbio/quantms-test-datasets/releases/tag/ci-raw-v1). Each RAW is a separate asset: Nextflow stages only the files named by the selected profile. The phospho profiles use two RAWs from PXD007058; the TMT, TMT correction, AlphaPeptDeep and MS2PIP profiles share one RAW from PXD000001.

Keep the RAW basenames and experimental metadata unchanged when updating the asset URLs. The full-size test profiles are not affected.
