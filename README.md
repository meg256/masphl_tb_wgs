# MASPHL TB WGS (Terra)

| Dockstore name | WDL | Purpose |
|---|---|---|
| MASPHL_TB_WGS | workflows/wf_masphl_tb_wgs.wdl | BaseSpace load, TheiaProk_Illumina_PE_PHB v3.1.1 per sample, QC and reports |
| MASPHL_TB_QC_Report | workflows/wf_tb_qc_report.wdl | QC and reports for an existing sample set |
| MASPHL_TB_BaseSpace_Load | workflows/wf_tb_basespace_load.wdl | Load step only |

## Layout

```
workflows/   WDL workflows
tasks/       task_basespace.wdl, task_terra_table.wdl (from meg256/terra_automation 13502ad), task_tb_qc_report.wdl
scripts/     check_run_and_samples.py (loader logic), tb_qc_report.py (QC logic); embedded into tasks/
config/      theiaprok_v3.1.1_outputs.tsv (TheiaProk outputs written to the data table)
tools/       embed_scripts.py, gen_theiaprok_outputs.py
tests/       pytest tests, fixtures, example inputs
```

## Per-run inputs (MASPHL_TB_WGS)

- `basespace_run_id` (required)
- `only_these_samples` (optional, comma-separated): load only these samples, from any project
- `extra_negative_control_ids` (optional, comma-separated): negative controls to load and flag; may be in any project of the run

Workspace defaults: `basespace_project` ("TB"), `access_token`, `terra_project`, `terra_workspace`.
Nested TheiaProk settings in the Terra configuration:
`theiaprok_illumina_pe.merlin_magic.call_tbp_parser = true`,
`theiaprok_illumina_pe.merlin_magic.tbp_parser_docker_image = "us-docker.pkg.dev/general-theiagen/theiagen/tbp-parser:2.8.1"`.

## Data table

- Row ID and `sample_sheet_id`: BaseSpace sample name (includes run name). `accession`: row ID with run name removed; TheiaProk samplename.
- Sample set name: BaseSpace run name.
- Loading stops if a row ID already exists from a different BaseSpace run (`allow_replacing_rows_from_other_runs`).

## Outputs per set

- `<set>.tb_lims_reports.csv`: tbp-parser LIMS reports, values unchanged, negative controls last
- `<set>.tb_qc_report.csv`: QC values and checks, LIMS ID and INH/RIF/PZA/EMB results, gene coverage, negative controls last
- `<set>.tb_run_record.csv`: submitter and submission, versions, inputs, thresholds, counts, md5 of inputs and reports

## QC rules

| Metric | Column | Rule |
|---|---|---|
| Coverage | est_coverage_raw | >= 40 (fail) |
| Mean Q | combined_mean_q_raw | > 30 (fail) |
| Species | gambit_predicted_taxon | Mycobacterium tuberculosis (fail) |
| Reference coverage | tbp_parser_genome_percent_coverage | >= 80 (fail) |
| MTB ID | M_DST_A01_ID | DNA of Mycobacterium ... detected (fail) |
| Drug targets | M_DST_B01_INH, D01_RIF, E01_PZA, F01_EMB | SOP result values; Pending Retest or unknown value (fail) |
| tbp-parser / TheiaProk version | tbp_parser_docker, theiaprok_illumina_pe_version | expected values (fail) |
| Contigs | number_contigs | >= 200 (warning) |
| Gene targets at 100% coverage | percent_gene_coverage.csv | < 70% (warning; `min_pct_gene_targets_full_coverage`) |

Negative controls (NEG/NTC prefix, `negative_control` = yes, or `extra_negative_control_ids`) are reported, not evaluated.

## Changing code

```
python tools/embed_scripts.py
python tools/gen_theiaprok_outputs.py
python -m pytest tests/ -q
miniwdl check workflows/wf_masphl_tb_wgs.wdl
```
