version 1.0

# MASPHL TB QC Report (standalone)
# QC and reports for a sample set already in the data table (e.g. a set run
# through TheiaProk outside MASPHL_TB_WGS, or a set to re-report with new
# thresholds). Launch with "Run workflow with inputs defined by file paths".
#
# Steps
#   1. read_sample_set      sample rows for the set, from the data table
#   2. get_submission_info  Terra submitter, submission ID, method version
#   3. tb_qc_report         QC + LIMS aggregate, QC report, run record
#   4. write_qc, write_set  QC columns to sample rows, report links to the set
#
# Negative controls: negative_control column = yes, or ID matches
# control_id_regex, or listed in extra_negative_control_ids.
#
# Outputs: the three report files, QC summary, table snapshot used, submission info.

import "../tasks/task_terra_table.wdl" as terra_table
import "../tasks/task_tb_qc_report.wdl" as tb_qc

workflow tb_qc_report_standalone {
  meta {
    description: "TB QC and reports for an existing sample set in the data table."
  }
  parameter_meta {
    sample_set_name: "Name of the sample set to report on."
    extra_negative_control_ids: "Optional. Comma-separated IDs of negative controls whose names don't start with NEG or NTC."
    min_pct_gene_targets_full_coverage: "Warning (not fail) when fewer than this percent of gene targets have 100% coverage at the tbp-parser minimum depth (10x default)."
  }

  input {
    String sample_set_name
    String? extra_negative_control_ids
    String terra_project
    String terra_workspace

    Float min_est_coverage_raw = 40
    Float min_combined_mean_q_raw = 30
    Float min_genome_percent_coverage = 80
    Float contigs_warning_at = 200
    Float min_pct_gene_targets_full_coverage = 70
    String expected_gambit_taxon = "Mycobacterium tuberculosis"
    String expected_tbp_parser_docker = "us-docker.pkg.dev/general-theiagen/theiagen/tbp-parser:2.8.1"
    String expected_theiaprok_version = "v3.1.1"

    String table_name = "sample"
    String control_id_regex = "^(NEG|NTC)"
    Boolean write_to_table = true
    Boolean require_submitter = true
  }

  String workflow_version = "0.1.0"

  call tb_qc.read_sample_set {
    input:
      terra_project = terra_project,
      terra_workspace = terra_workspace,
      sample_set_name = sample_set_name,
      table_name = table_name
  }

  call tb_qc.get_submission_info {
    input:
      any_output_path = "~{read_sample_set.samples_tsv}",
      terra_project = terra_project,
      terra_workspace = terra_workspace,
      require_submitter = require_submitter
  }

  call tb_qc.tb_qc_report {
    input:
      samples_tsv = read_sample_set.samples_tsv,
      lims_sample_ids = read_sample_set.lims_sample_ids,
      lims_files = read_sample_set.lims_paths,
      coverage_sample_ids = read_sample_set.coverage_sample_ids,
      coverage_files = read_sample_set.coverage_paths,
      submission_info_tsv = get_submission_info.submission_info_tsv,
      run_info = [
        ["workflow", "MASPHL_TB_QC_Report"],
        ["workflow_version", workflow_version],
        ["terra_workspace", terra_project + "/" + terra_workspace],
        ["table_name", table_name],
        ["table_snapshot_tsv", "~{read_sample_set.samples_tsv}"],
        ["workflow_inputs_json", "~{get_submission_info.workflow_inputs_json}"]
      ],
      set_name = sample_set_name,
      table_name = table_name,
      control_id_regex = control_id_regex,
      extra_negative_control_ids = extra_negative_control_ids,
      min_est_coverage_raw = min_est_coverage_raw,
      min_combined_mean_q_raw = min_combined_mean_q_raw,
      min_genome_percent_coverage = min_genome_percent_coverage,
      contigs_warning_at = contigs_warning_at,
      min_pct_gene_targets_full_coverage = min_pct_gene_targets_full_coverage,
      expected_gambit_taxon = expected_gambit_taxon,
      expected_tbp_parser_docker = expected_tbp_parser_docker,
      expected_theiaprok_version = expected_theiaprok_version
  }

  if (write_to_table) {
    call terra_table.update_terra_table as write_qc {
      input:
        terra_project = terra_project,
        terra_workspace = terra_workspace,
        table_name = table_name,
        rows_tsv = tb_qc_report.qc_table_rows_tsv,
        check_previous_run = false
    }
    call terra_table.make_set_row {
      input:
        table_name = table_name,
        set_name = sample_set_name,
        columns = ["tb_lims_reports_csv", "tb_qc_report_csv", "tb_run_record_csv",
                   "tb_workflow_version", "tb_submitter"],
        values = ["~{tb_qc_report.lims_reports_csv}", "~{tb_qc_report.qc_report_csv}",
                  "~{tb_qc_report.run_record_csv}", "qc-" + workflow_version, get_submission_info.submitter]
    }
    call terra_table.update_terra_table as write_set {
      input:
        terra_project = terra_project,
        terra_workspace = terra_workspace,
        table_name = table_name + "_set",
        rows_tsv = make_set_row.set_row_tsv,
        check_previous_run = false
    }
  }

  output {
    File tb_lims_reports_csv = tb_qc_report.lims_reports_csv
    File tb_qc_report_csv = tb_qc_report.qc_report_csv
    File tb_run_record_csv = tb_qc_report.run_record_csv
    File tb_qc_summary = tb_qc_report.qc_summary
    File table_snapshot_tsv = read_sample_set.samples_tsv
    String submitter = get_submission_info.submitter
    File workflow_inputs_json = get_submission_info.workflow_inputs_json
    File? qc_table_update_log = write_qc.update_log
    File? set_table_update_log = write_set.update_log
  }
}
