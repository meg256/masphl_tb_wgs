version 1.0

# TB BaseSpace Load
# Copied from meg256/terra_automation workflows/wf_basespace_load.wdl (commit
# 13502ad, v0.3.2) and changed for TB. Sub-workflow of MASPHL_TB_WGS; can also
# be launched alone ("Run workflow with inputs defined by file paths").
#
# Steps
#   1. check_inputs            input check, before BaseSpace is touched
#   2. get_basespace_run_info  snapshot of the run (datasets, read counts, sheet)
#   3. check_run_and_samples   decide what to load; stop on bad inputs
#   4. register_samples        sample rows + sample set to the data table
#   5. fetch_basespace_reads   FASTQs per sample, lanes joined
#   6. write_reads             read1/read2 paths back to the rows
#
# Row ID = BaseSpace sample name (includes the run name). Column "accession" =
# that name with the run name removed. Sample set name = BaseSpace run name.
#
# Outputs: per-sample read files and IDs, loader report files, sample set name.

import "../tasks/task_basespace.wdl" as basespace
import "../tasks/task_terra_table.wdl" as terra_table

workflow tb_basespace_load {
  meta {
    description: "Load one BaseSpace run into the TB Terra workspace: check the run, register samples, fetch reads."
  }
  parameter_meta {
    basespace_run_id: "Number from the run's BaseSpace URL: basespace.illumina.com/run/<number>/details"
    only_these_samples: "Optional. Comma-separated sample IDs to load from this run, from any project. Controls are not added automatically."
    extra_negative_control_ids: "Optional. Comma-separated IDs of negative controls to load and flag: names that don't start with NEG or NTC, or controls in another BaseSpace project of this run."
    basespace_project: "BaseSpace project holding the TB samples. Ignored when only_these_samples is set."
    table_name: "Data table to write to. Use e.g. 'sample_test' while testing."
    write_to_table: "false = check and fetch only, write nothing to the data table."
    allow_replacing_rows_from_other_runs: "false = stop if a sample ID already exists in the table from a different BaseSpace run."
  }

  input {
    # ---- per run ---------------------------------------------------------
    String basespace_run_id
    String? only_these_samples
    String? extra_negative_control_ids

    # ---- workspace defaults -----------------------------------------------
    String basespace_project = "TB"
    String access_token
    String api_server = "https://api.basespace.illumina.com"
    String terra_project
    String terra_workspace

    # ---- rarely changed ----------------------------------------------------
    String table_name = "sample"
    Boolean write_to_table = true
    String? sample_set_name
    String control_id_regex = "^(NEG|NTC)"
    Boolean allow_incomplete_run = false
    Boolean allow_replacing_rows_from_other_runs = false
    Boolean clear_old_columns_on_rerun = true
    String loader_version = "tb-0.2.0"
  }

  call basespace.check_run_and_samples as check_inputs {
    input:
      validate_only = true,
      basespace_run_id = basespace_run_id,
      basespace_project = basespace_project,
      only_these_samples = only_these_samples,
      extra_negative_control_ids = extra_negative_control_ids,
      control_id_regex = control_id_regex,
      sample_set_name = sample_set_name,
      table_name = table_name,
      loader_version = loader_version
  }

  call basespace.get_basespace_run_info {
    input:
      wait_for = check_inputs.check_summary,
      basespace_run_id = basespace_run_id,
      api_server = api_server,
      access_token = access_token
  }

  call basespace.check_run_and_samples {
    input:
      snapshot = get_basespace_run_info.snapshot,
      basespace_run_id = basespace_run_id,
      basespace_project = basespace_project,
      only_these_samples = only_these_samples,
      extra_negative_control_ids = extra_negative_control_ids,
      control_id_regex = control_id_regex,
      allow_incomplete_run = allow_incomplete_run,
      sample_set_name = sample_set_name,
      table_name = table_name,
      loader_version = loader_version
  }

  if (write_to_table) {
    call terra_table.update_terra_table as register_samples {
      input:
        terra_project = terra_project,
        terra_workspace = terra_workspace,
        table_name = table_name,
        rows_tsv = check_run_and_samples.sample_rows_tsv,
        membership_tsv = check_run_and_samples.membership_tsv,
        check_previous_run = true,
        stop_if_rows_from_other_run = !allow_replacing_rows_from_other_runs,
        clear_old_columns_on_rerun = clear_old_columns_on_rerun
    }
  }

  # fetch_table row: [sample_id, dataset_ids, accession, negative_control]
  scatter (row in check_run_and_samples.fetch_table) {
    call basespace.fetch_basespace_reads {
      input:
        sample_id = row[0],
        dataset_ids = row[1],
        api_server = api_server,
        access_token = access_token
    }
    String fetched_id = row[0]
    String fetched_accession = row[2]
    String fetched_negative_control = row[3]
    String read1_path = fetch_basespace_reads.read1
    String read2_path = fetch_basespace_reads.read2
  }

  if (write_to_table) {
    call terra_table.make_read_rows {
      input:
        table_name = table_name,
        sample_ids = fetched_id,
        read1 = read1_path,
        read2 = read2_path,
        read_pairs = fetch_basespace_reads.read_pairs
    }
    call terra_table.update_terra_table as write_reads {
      input:
        terra_project = terra_project,
        terra_workspace = terra_workspace,
        table_name = table_name,
        rows_tsv = make_read_rows.read_rows_tsv,
        check_previous_run = false,
        wait_for = register_samples.update_log
    }
  }

  output {
    File check_summary = check_run_and_samples.check_summary
    File check_report = check_run_and_samples.check_report
    File sample_rows = check_run_and_samples.sample_rows_tsv
    String sample_set = check_run_and_samples.sample_set
    File basespace_snapshot = get_basespace_run_info.snapshot
    String basespace_cli_version = get_basespace_run_info.bs_cli_version
    Array[String] loaded_sample_ids = fetched_id
    Array[String] loaded_accessions = fetched_accession
    Array[String] loaded_negative_controls = fetched_negative_control
    Array[File] read1 = fetch_basespace_reads.read1
    Array[File] read2 = fetch_basespace_reads.read2
    Array[Int] read_pairs = fetch_basespace_reads.read_pairs
    File? replaced_rows = register_samples.replaced_rows
    File? table_update_log = register_samples.update_log
    File? read_paths_update_log = write_reads.update_log
  }
}
