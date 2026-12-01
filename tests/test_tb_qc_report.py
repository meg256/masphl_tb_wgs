"""
Tests for scripts/tb_qc_report.py.

LIMS reports are built from tests/fixtures/TBPOS261127.lims_report.csv
(tbp-parser 2.8.1 positive control) with single values changed.

Run:  python -m pytest tests/ -q
"""
import csv
import os
import sys

HERE = os.path.dirname(__file__)
sys.path.insert(0, os.path.join(HERE, "..", "scripts"))
import tb_qc_report as qc  # noqa: E402

FIXTURE = os.path.join(HERE, "fixtures", "TBPOS261127.lims_report.csv")
DOCKER = "us-docker.pkg.dev/general-theiagen/theiagen/tbp-parser:2.8.1"
GENES = ["katG", "fabG1", "inhA", "rpoB", "pncA", "embA", "embB", "gyrA", "gyrB", "rrs"]

GOOD = {"est_coverage_raw": "85.3", "combined_mean_q_raw": "34.1",
        "gambit_predicted_taxon": "Mycobacterium tuberculosis", "number_contigs": "120",
        "tbp_parser_genome_percent_coverage": "98.7", "theiaprok_illumina_pe_version": "PHB v3.1.1",
        "tbp_parser_version": "tbp-parser v2.8.1", "tbp_parser_docker": DOCKER,
        "read_screen_raw": "PASS", "read_screen_clean": "PASS"}


def fixture_row():
    with open(FIXTURE, newline="") as fh:
        r = csv.DictReader(fh)
        return r.fieldnames, next(r)


def write_lims(path, accession, **changes):
    header, row = fixture_row()
    row = dict(row)
    row["MDL sample accession numbers"] = accession
    row.update(changes)
    with open(path, "w", newline="") as fh:
        w = csv.DictWriter(fh, fieldnames=header, lineterminator="\n")
        w.writeheader()
        w.writerow(row)
    return str(path)


def write_cov(path, accession, low=0):
    with open(path, "w", newline="") as fh:
        w = csv.writer(fh, lineterminator="\n")
        w.writerow(["Sample_accession_number", "Gene", "Percent_Coverage", "Warning"])
        for i, g in enumerate(GENES):
            w.writerow([accession, g, "95.5" if i < low else "100.0", ""])
    return str(path)


def setup(tmp_path, samples):
    """samples: list of (sample_id, sample_row_dict, lims_changes or None, low_cov_genes)."""
    cols = ["accession", "negative_control", "basespace_run_id", "basespace_run_name", "load_status"] + list(GOOD)
    with open(tmp_path / "samples.tsv", "w", newline="") as fh:
        w = csv.writer(fh, delimiter="\t", lineterminator="\n")
        w.writerow(["entity:sample_id"] + cols)
        for sid, rec, _l, _c in samples:
            w.writerow([sid] + [rec.get(c, "") for c in cols])
    with open(tmp_path / "lims.tsv", "w") as lf, open(tmp_path / "cov.tsv", "w") as cf:
        for sid, rec, lims, low in samples:
            acc = rec.get("accession", sid)
            if lims is not None:
                lf.write("%s\t%s\n" % (sid, write_lims(tmp_path / (acc + ".lims_report.csv"), acc, **lims)))
                cf.write("%s\t%s\n" % (sid, write_cov(tmp_path / (acc + ".percent_gene_coverage.csv"), acc, low)))
    with open(tmp_path / "run_info.tsv", "w") as fh:
        fh.write("submitter\tlab.user@example.org\nworkflow_version\t0.1.0\n")


def run(tmp_path, *extra):
    out = tmp_path / "out"
    args = ["--samples", str(tmp_path / "samples.tsv"), "--lims-list", str(tmp_path / "lims.tsv"),
            "--coverage-list", str(tmp_path / "cov.tsv"), "--run-info", str(tmp_path / "run_info.tsv"),
            "--set-name", "MA-M05166-260417", "--out-dir", str(out),
            "--expected-tbp-parser-docker", DOCKER, "--expected-theiaprok-version", "v3.1.1"] + list(extra)
    assert qc.main(args) == 0
    return out


def read(path):
    with open(path, newline="") as fh:
        return list(csv.DictReader(fh))


def report(out):
    return {r["sample_id"]: r for r in read(out / "MA-M05166-260417.tb_qc_report.csv")}


def s(acc, **kw):
    rec = dict(GOOD, accession=acc, negative_control="no", basespace_run_id="1",
               basespace_run_name="MA-M05166-260417", load_status="loaded")
    rec.update(kw)
    return rec


def test_positive_control_passes_and_lims_copied_unchanged(tmp_path):
    setup(tmp_path, [("TBPOS261127", s("TBPOS261127"), {}, 0)])
    out = run(tmp_path)
    r = report(out)["TBPOS261127"]
    assert r["qc_status"] == "PASS", r["qc_fail_reasons"]
    assert r["INH_check"] == r["RIF_check"] == r["PZA_check"] == r["EMB_check"] == "PASS"
    assert r["id_check"] == "PASS" and r["M_DST_O01_Lineage"] == "lineage4"
    assert r["M_DST_B04_inhA"] == "c.-777C>T" and r["coverage_katG"] == "100"
    assert r["pct_gene_targets_100pct_coverage"] == "100"
    with open(FIXTURE) as a, open(out / "MA-M05166-260417.tb_lims_reports.csv") as b:
        assert a.read().strip() == b.read().strip()


def test_pending_retest_fails_drug_target(tmp_path):
    setup(tmp_path, [("S1", s("S1"), {"M_DST_D01_RIF": "Pending Retest"}, 0)])
    r = report(run(tmp_path))["S1"]
    assert r["qc_status"] == "FAIL" and r["RIF_check"] == "FAIL"
    assert "RIF: Pending Retest" in r["qc_fail_reasons"]


def test_all_sop_drug_results_pass(tmp_path):
    setup(tmp_path, [
        ("S1", s("S1"), {"M_DST_D01_RIF": "Predicted low-level resistance to rifampin. May test susceptible by phenotypic methods",
                         "M_DST_B01_INH": "The detected mutation(s) have uncertain significance. Resistance to isoniazid cannot be ruled out"}, 0),
        ("S2", s("S2"), {"M_DST_D01_RIF": "Predicted resistance to rifampin",
                         "M_DST_E01_PZA": "Mutation(s) associated with resistance to pyrazinamide detected"}, 0)])
    r = report(run(tmp_path))
    assert r["S1"]["qc_status"] == "PASS" and r["S2"]["qc_status"] == "PASS"


def test_unrecognized_drug_result_fails(tmp_path):
    setup(tmp_path, [("S1", s("S1"), {"M_DST_F01_EMB": "Something new"}, 0)])
    r = report(run(tmp_path))["S1"]
    assert r["EMB_check"] == "FAIL" and "unrecognized result" in r["qc_fail_reasons"]


def test_mtb_not_detected_fails(tmp_path):
    setup(tmp_path, [("S1", s("S1"), {"M_DST_A01_ID": "DNA of Mycobacterium tuberculosis complex NOT detected"}, 7)])
    r = report(run(tmp_path))["S1"]
    assert r["id_check"] == "FAIL" and r["qc_status"] == "FAIL"
    assert r["pct_gene_targets_100pct_coverage"] == "30"
    assert r["pct_gene_targets_100pct_coverage_check"] == "WARN"


def test_bovis_bcg_counts_as_detected(tmp_path):
    setup(tmp_path, [("S1", s("S1"), {"M_DST_A01_ID": "DNA of Mycobacterium bovis BCG detected; DNA of Mycobacterium tuberculosis species detected"}, 0)])
    assert report(run(tmp_path))["S1"]["id_check"] == "PASS"


def test_thresholds(tmp_path):
    setup(tmp_path, [
        ("LOWCOV", s("LOWCOV", est_coverage_raw="39.9"), {}, 0),
        ("Q30", s("Q30", combined_mean_q_raw="30"), {}, 0),
        ("GENOME", s("GENOME", tbp_parser_genome_percent_coverage="79.99"), {}, 0),
        ("EDGE", s("EDGE", est_coverage_raw="40", tbp_parser_genome_percent_coverage="80", combined_mean_q_raw="30.01"), {}, 0)])
    r = report(run(tmp_path))
    assert r["LOWCOV"]["est_coverage_raw_check"] == "FAIL"
    assert r["Q30"]["combined_mean_q_raw_check"] == "FAIL"
    assert r["GENOME"]["tbp_parser_genome_percent_coverage_check"] == "FAIL"
    assert r["EDGE"]["qc_status"] == "PASS"


def test_contigs_and_gene_coverage_are_warnings_only(tmp_path):
    setup(tmp_path, [("S1", s("S1", number_contigs="250"), {}, 2)])
    r = report(run(tmp_path, "--min-pct-gene-targets-full-coverage", "90"))["S1"]
    assert r["qc_status"] == "PASS"
    assert r["number_contigs_check"] == "WARN"
    assert r["pct_gene_targets_100pct_coverage"] == "80"
    assert r["pct_gene_targets_100pct_coverage_check"] == "WARN"
    assert "number_contigs 250" in r["qc_warnings"]


def test_wrong_taxon_and_missing_metrics(tmp_path):
    setup(tmp_path, [("NTM", s("NTM", gambit_predicted_taxon="Mycobacterium avium"), None, 0),
                     ("EMPTY", s("EMPTY", est_coverage_raw="", combined_mean_q_raw=""), None, 0)])
    r = report(run(tmp_path))
    assert r["NTM"]["gambit_predicted_taxon_check"] == "FAIL"
    assert "no tbp-parser LIMS report" in r["NTM"]["qc_fail_reasons"]
    assert "est_coverage_raw missing" in r["EMPTY"]["qc_fail_reasons"]


def test_wrong_tbp_parser_docker_or_theiaprok_version_fails(tmp_path):
    setup(tmp_path, [("S1", s("S1", tbp_parser_docker=DOCKER.replace("2.8.1", "2.6.0")), {}, 0),
                     ("S2", s("S2", theiaprok_illumina_pe_version="PHB v3.0.0"), {}, 0)])
    r = report(run(tmp_path))
    assert "tbp_parser_docker" in r["S1"]["qc_fail_reasons"]
    assert "theiaprok_illumina_pe_version" in r["S2"]["qc_fail_reasons"]


def test_negative_controls_last_and_not_evaluated(tmp_path):
    setup(tmp_path, [("NTC-1", s("NTC-1", est_coverage_raw="0.1"), None, 0),
                     ("BLANK", s("BLANK"), {}, 0),
                     ("S2", s("S2"), {}, 0),
                     ("S1", s("S1"), {}, 0)])
    out = run(tmp_path, "--extra-negative-control-ids", "BLANK")
    rows = read(out / "MA-M05166-260417.tb_qc_report.csv")
    assert [r["sample_id"] for r in rows] == ["S1", "S2", "BLANK", "NTC-1"]
    assert [r["qc_status"] for r in rows] == ["PASS", "PASS", "NEG_CONTROL", "NEG_CONTROL"]
    assert rows[3]["qc_fail_reasons"] == "" and rows[3]["est_coverage_raw_check"] == "FAIL"
    lims = read(out / "MA-M05166-260417.tb_lims_reports.csv")
    assert [r["MDL sample accession numbers"] for r in lims] == ["S1", "S2", "BLANK"]


def test_sample_not_fetched_fails(tmp_path):
    setup(tmp_path, [("S1", s("S1", load_status="no_reads", est_coverage_raw=""), None, 0)])
    r = report(run(tmp_path))["S1"]
    assert r["qc_status"] == "FAIL" and r["qc_fail_reasons"].startswith("load_status no_reads")


def test_metrics_file_overrides_samples(tmp_path):
    setup(tmp_path, [("S1", s("S1", est_coverage_raw=""), {}, 0)])
    with open(tmp_path / "metrics.tsv", "w") as fh:
        fh.write("entity:sample_id\test_coverage_raw\tnumber_contigs\nS1\t66\t\n")
    r = report(run(tmp_path, "--metrics", str(tmp_path / "metrics.tsv")))["S1"]
    assert r["est_coverage_raw"] == "66" and r["number_contigs"] == "120"


def test_run_record_and_table_rows(tmp_path):
    setup(tmp_path, [("S1", s("S1"), {}, 0), ("S2", s("S2", est_coverage_raw="10"), {}, 0),
                     ("NTC-1", s("NTC-1"), None, 0)])
    out = run(tmp_path)
    rec = {r["field"]: r["value"] for r in read(out / "MA-M05166-260417.tb_run_record.csv")}
    assert rec["submitter"] == "lab.user@example.org"
    assert rec["samples_total"] == "3" and rec["samples_pass"] == "1" and rec["samples_fail"] == "1"
    assert rec["negative_control_ids"] == "NTC-1" and rec["failed_sample_ids"] == "S2"
    assert len(rec["md5_MA-M05166-260417.tb_qc_report.csv"]) == 32
    assert "md5_lims_report:S1" in rec
    with open(out / "qc_table_rows.tsv") as fh:
        t = list(csv.DictReader(fh, delimiter="\t"))
    assert t[0]["entity:sample_id"] == "S1" and t[0]["tb_qc_status"] == "PASS"


def test_embedded_copy_in_wdl_matches_script():
    sys.path.insert(0, os.path.join(HERE, "..", "tools"))
    import embed_scripts
    assert embed_scripts.check(), "Embedded script is stale: run python tools/embed_scripts.py"
