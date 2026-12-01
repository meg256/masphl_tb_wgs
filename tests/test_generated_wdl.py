"""Generated TheiaProk wiring in workflows/wf_masphl_tb_wgs.wdl is current."""
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "tools"))
import gen_theiaprok_outputs  # noqa: E402


def test_theiaprok_columns_up_to_date():
    assert gen_theiaprok_outputs.check(), "run python tools/gen_theiaprok_outputs.py"


def test_required_qc_columns_are_wired():
    outs, _clashes = gen_theiaprok_outputs.load_outputs()
    for col in ["est_coverage_raw", "combined_mean_q_raw", "gambit_predicted_taxon", "number_contigs",
                "tbp_parser_genome_percent_coverage", "tbp_parser_docker", "tbp_parser_version",
                "theiaprok_illumina_pe_version", "tbp_parser_lims_report_csv", "tbp_parser_coverage_report"]:
        assert col in outs
