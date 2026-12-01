"""
Simulated BaseSpace runs for check_run_and_samples.py (TB loader).

Each test builds a fake snapshot (what get_basespace_run_info would download)
and runs the real script on it. Adapted from meg256/terra_automation.

Run:  python -m pytest tests/ -q
"""
import csv
import json
import os
import sys

import pytest

HERE = os.path.dirname(__file__)
sys.path.insert(0, os.path.join(HERE, "..", "scripts"))
import check_run_and_samples as crs  # noqa: E402

RUN_ID = "332775445"
RUN_NAME = "MA-M05166-260417"
FASTQ = "illumina.fastq.v1.8"


# ---------------------------------------------------------------- helpers ---

def ds(name, project, ds_id, reads=50000, dtype=FASTQ, date="2026-11-10T15:00:00Z"):
    return {"Id": ds_id, "Name": name, "Project.Name": project, "Project.Id": "p_" + project,
            "DataSetType.Id": dtype, "DateCreated": date, "_reads": reads}


def v1_sheet(rows):
    """rows: (Sample_ID, Sample_Name, Sample_Project)"""
    head = ("[Header],,,\nLocal Run Manager Analysis Id,1,,\nExperiment Name,RUN,,\n,,,\n"
            "[Reads],,,\n151,,,\n151,,,\n,,,\n[Data],,,\n"
            "Sample_ID,Sample_Name,Description,Sample_Project\n")
    return head + "".join(f"{a},{b},,{c}\n" for a, b, c in rows)


def v2_sheet(rows):
    """MiSeq i100 / NextSeq 2000 style sample sheet (v2)."""
    out = ("[Header],\nFileFormatVersion,2\nRunName,RUN\n\n[BCLConvert_Settings],\n"
           "SoftwareVersion,4.2\n\n[BCLConvert_Data],,,\nSample_ID,Index,Index2\n")
    out += "".join(f"{a},AAAA,CCCC\n" for a, _b, _c in rows)
    out += "\n[Cloud_Data],,\nSample_ID,ProjectName,LibraryName\n"
    out += "".join(f"{a},{c},{b}\n" for a, b, c in rows)
    return out


def make_snapshot(tmp_path, datasets, sheet=None, status="Complete", attrs=True):
    snap = tmp_path / "snap"
    (snap / "attributes").mkdir(parents=True)
    (snap / "run.json").write_text(json.dumps({
        "Id": int(RUN_ID), "Name": RUN_NAME, "ExperimentName": RUN_NAME,
        "Status": status, "DateCreated": "2026-11-10T14:00:00.0000000Z"}))
    with open(snap / "datasets.csv", "w", newline="") as fh:
        w = csv.writer(fh)
        w.writerow(["Id", "Name", "Project.Name", "Project.Id", "DataSetType.Id", "DateCreated"])
        for d in datasets:
            w.writerow([d["Id"], d["Name"], d["Project.Name"], d["Project.Id"],
                        d["DataSetType.Id"], d["DateCreated"]])
            if attrs and d["_reads"] is not None:
                (snap / "attributes" / f"{d['Id']}.csv").write_text(
                    f"Name,Value\nTotalReadsPF,{d['_reads']}\nIsPairedEnd,true\n")
    if sheet is not None:
        (snap / "run_files" / "Files").mkdir(parents=True)
        (snap / "run_files" / "Files" / "SampleSheet.csv").write_text(sheet)
    return snap


def run(tmp_path, snap, **kw):
    out = tmp_path / "out"
    args = ["--snapshot-dir", str(snap), "--out-dir", str(out), "--run-id", kw.pop("run_id", RUN_ID),
            "--loader-version", "test"]
    for k, v in kw.items():
        args += ["--" + k.replace("_", "-"), v]
    code = crs.main(args)
    summary = (out / "check_summary.txt").read_text()
    return code, out, summary


def rows(path):
    with open(path, newline="") as fh:
        return list(csv.DictReader(fh, delimiter="\t"))


def fetch(out):
    with open(out / "to_fetch.tsv") as fh:
        return [line.rstrip("\n").split("\t") for line in fh if line.strip()]


S1 = "26MSL00001-" + RUN_NAME
S2 = "26MSL00002-" + RUN_NAME
NTC = "NTC-" + RUN_NAME
STD = [ds(NTC, "TB", "ds.1", reads=120), ds(S1, "TB", "ds.2"), ds(S2, "TB", "ds.3")]
STD_SHEET = v1_sheet([(NTC, NTC, "TB"), (S1, S1, "TB"), (S2, S2, "TB")])


# ------------------------------------------------------------------ tests ---

def test_normal_single_project_run(tmp_path):
    code, out, summary = run(tmp_path, make_snapshot(tmp_path, STD, STD_SHEET), project="TB")
    assert code == 0
    r = rows(out / "sample_rows.tsv")
    assert [x["entity:sample_id"] for x in r] == [NTC, S1, S2]
    assert [x["accession"] for x in r] == ["NTC", "26MSL00001", "26MSL00002"]
    assert {x["batchid"] for x in r} == {RUN_NAME}
    assert {x["pathogen"] for x in r} == {"TB"}
    assert [x["negative_control"] for x in r] == ["yes", "no", "no"]
    assert (out / "sample_set_name.txt").read_text() == RUN_NAME
    assert fetch(out) == [[NTC, "ds.1", "NTC", "yes"], [S1, "ds.2", "26MSL00001", "no"],
                          [S2, "ds.3", "26MSL00002", "no"]]
    assert "WARNINGS" not in summary


def test_accession_from():
    a = crs.accession_from
    assert a("26MSL00001-MA-M05166-260417", [RUN_NAME]) == "26MSL00001"
    assert a("26MSL00001_MA-M05166-260417", [RUN_NAME]) == "26MSL00001"
    assert a("MA-M05166-260417-26MSL00001", [RUN_NAME]) == "26MSL00001"
    assert a("26MSL00001-ma-m05166-260417", [RUN_NAME]) == "26MSL00001"
    assert a("TBPOS261127", [RUN_NAME]) == "TBPOS261127"
    assert a(RUN_NAME, [RUN_NAME]) == RUN_NAME
    assert a("X1-MA_M05166_260417", ["MA_M05166_260417"]) == "X1"


def test_sample_without_run_name_keeps_id_as_accession(tmp_path):
    data = STD + [ds("TBPOS261127", "TB", "ds.4")]
    code, out, _s = run(tmp_path, make_snapshot(tmp_path, data), project="TB")
    assert code == 0
    r = {x["entity:sample_id"]: x for x in rows(out / "sample_rows.tsv")}
    assert r["TBPOS261127"]["accession"] == "TBPOS261127"


def test_two_samples_same_accession_fails(tmp_path):
    data = [ds(S1, "TB", "ds.1"), ds("26MSL00001", "TB", "ds.2")]
    code, _o, summary = run(tmp_path, make_snapshot(tmp_path, data), project="TB")
    assert code == 1 and "would all report as accession '26MSL00001'" in summary


def test_bad_run_id_and_missing_project(tmp_path):
    snap = make_snapshot(tmp_path, STD, STD_SHEET)
    code, _o, summary = run(tmp_path, snap, run_id=RUN_NAME, project="TB")
    assert code == 1 and "number from the run's BaseSpace URL" in summary
    code, _o, summary = run(tmp_path, snap)
    assert code == 1 and "basespace_project is empty" in summary


def test_project_not_in_run_lists_projects(tmp_path):
    code, _o, summary = run(tmp_path, make_snapshot(tmp_path, STD, STD_SHEET), project="Other")
    assert code == 1
    assert "Project 'Other' has no FASTQ datasets" in summary and "TB" in summary


def test_multi_project_run_filters_to_target(tmp_path):
    data = STD + [ds("WW-001", "Wastewater", "ds.9"), ds("NTC-WW", "Wastewater", "ds.10", reads=40)]
    sheet = v1_sheet([(NTC, NTC, "TB"), (S1, S1, "TB"), (S2, S2, "TB"),
                      ("WW-001", "WW-001", "Wastewater"), ("NTC-WW", "NTC-WW", "Wastewater")])
    code, out, summary = run(tmp_path, make_snapshot(tmp_path, data, sheet), project="TB")
    assert code == 0
    assert [x["entity:sample_id"] for x in rows(out / "sample_rows.tsv")] == [NTC, S1, S2]
    report = {x["basespace_name"]: x["status"] for x in rows(out / "check_report.tsv")}
    assert report["WW-001"] == "other_project" and report["NTC-WW"] == "other_project"
    assert "WARNINGS" not in summary


def test_nextseq_lanes_are_joined_in_lane_order(tmp_path):
    data = [ds("MA0201_L002", "P", "ds.b", reads=10), ds("MA0201_L001", "P", "ds.a", reads=12),
            ds("MA0201_L004", "P", "ds.d", reads=9), ds("MA0201_L003", "P", "ds.c", reads=11),
            ds("MA02010_L001", "P", "ds.z", reads=5)]
    code, out, _s = run(tmp_path, make_snapshot(tmp_path, data), project="P")
    assert code == 0
    assert [f[:2] for f in fetch(out)] == [["MA0201", "ds.a,ds.b,ds.c,ds.d"], ["MA02010", "ds.z"]]
    r = {x["entity:sample_id"]: x for x in rows(out / "sample_rows.tsv")}
    assert r["MA0201"]["basespace_reads_pf"] == "42"
    assert r["MA0201"]["sample_sheet_id"] == "MA0201"


def test_underscore_renamed_to_hyphen_keeps_original_id(tmp_path):
    data = [ds("MA-0301", "P", "ds.1"), ds("NTC-1", "P", "ds.2", reads=3)]
    sheet = v1_sheet([("MA_0301", "MA_0301", "P"), ("NTC_1", "NTC_1", "P")])
    code, out, summary = run(tmp_path, make_snapshot(tmp_path, data, sheet), project="P")
    assert code == 0
    r = rows(out / "sample_rows.tsv")
    assert [x["entity:sample_id"] for x in r] == ["MA_0301", "NTC_1"]
    assert r[1]["negative_control"] == "yes"
    assert "WARNINGS" not in summary


def test_duplicate_dataset_is_reported_not_loaded(tmp_path):
    data = STD + [ds(S1, "TB", "ds.2b", date="2026-11-11T09:00:00Z")]
    code, out, summary = run(tmp_path, make_snapshot(tmp_path, data, STD_SHEET), project="TB")
    assert code == 0
    assert S1 not in [x["entity:sample_id"] for x in rows(out / "sample_rows.tsv")]
    assert "requeued sample" in summary
    report = {x["dataset_ids"]: x["status"] for x in rows(out / "check_report.tsv")}
    assert report["ds.2,ds.2b"] == "duplicate_datasets"


def test_undetermined_and_non_fastq_are_ignored(tmp_path):
    data = STD + [ds("Undetermined", "TB", "ds.u"), ds("some-analysis", "TB", "ds.x", dtype="common.files")]
    code, out, _s = run(tmp_path, make_snapshot(tmp_path, data, STD_SHEET), project="TB")
    assert code == 0
    assert len(rows(out / "sample_rows.tsv")) == 3


def test_zero_read_control_added_but_not_fetched(tmp_path):
    data = [ds(NTC, "TB", "ds.1", reads=0), ds(S1, "TB", "ds.2")]
    code, out, summary = run(tmp_path, make_snapshot(tmp_path, data), project="TB")
    assert code == 0
    r = {x["entity:sample_id"]: x for x in rows(out / "sample_rows.tsv")}
    assert r[NTC]["load_status"] == "no_reads"
    assert [f[0] for f in fetch(out)] == [S1]
    assert "WARNINGS" not in summary


def test_zero_read_patient_sample_is_a_warning(tmp_path):
    data = [ds(NTC, "TB", "ds.1"), ds(S1, "TB", "ds.2", reads=0)]
    code, _o, summary = run(tmp_path, make_snapshot(tmp_path, data), project="TB")
    assert code == 0 and "WARNINGS" in summary and S1 + ": 0 reads" in summary


def test_samplesheet_mismatches_are_warnings(tmp_path):
    sheet = v1_sheet([(S1, S1, "TB"), (S2, S2, "TB"), ("26MSL00099", "26MSL00099", "TB")])
    code, _o, summary = run(tmp_path, make_snapshot(tmp_path, STD, sheet), project="TB")
    assert code == 0
    assert "26MSL00099: on the sample sheet but has no FASTQ dataset" in summary
    assert NTC + ": has FASTQs in BaseSpace but is not on the sample sheet" in summary


def test_no_samplesheet_still_uses_run_name(tmp_path):
    code, out, summary = run(tmp_path, make_snapshot(tmp_path, STD), project="TB")
    assert code == 0
    assert {x["batchid"] for x in rows(out / "sample_rows.tsv")} == {RUN_NAME}
    assert "No sample sheet found" in summary


def test_v2_samplesheet_miseq_i100(tmp_path):
    sheet = v2_sheet([(NTC, NTC, "TB"), (S1, S1, "TB"), (S2, S2, "TB")])
    code, out, _s = run(tmp_path, make_snapshot(tmp_path, STD, sheet), project="TB")
    assert code == 0 and len(rows(out / "sample_rows.tsv")) == 3


def test_only_these_samples_any_project_no_auto_controls(tmp_path):
    data = STD + [ds("WW-001", "Wastewater", "ds.9")]
    code, out, summary = run(tmp_path, make_snapshot(tmp_path, data, STD_SHEET),
                             project="TB", only_these_samples=" " + S2 + ",WW-001 ")
    assert code == 0
    assert [x["entity:sample_id"] for x in rows(out / "sample_rows.tsv")] == [S2, "WW-001"]
    assert "No negative controls" in summary


def test_only_these_samples_missing_id_fails(tmp_path):
    code, out, summary = run(tmp_path, make_snapshot(tmp_path, STD, STD_SHEET),
                             only_these_samples=S1 + ", MA9999")
    assert code == 1 and "MA9999" in summary and "not in run" in summary
    assert not (out / "sample_rows.tsv").exists()


def test_only_these_samples_space_separated_fails(tmp_path):
    code, _o, summary = run(tmp_path, make_snapshot(tmp_path, STD, STD_SHEET),
                            only_these_samples=S1 + " " + S2)
    assert code == 1 and "Separate sample IDs with commas" in summary


def test_extra_negative_control(tmp_path):
    data = STD + [ds("BLANK7", "TB", "ds.8", reads=10)]
    code, out, summary = run(tmp_path, make_snapshot(tmp_path, data), project="TB",
                             extra_negative_control_ids="BLANK7")
    assert code == 0
    r = {x["entity:sample_id"]: x["negative_control"] for x in rows(out / "sample_rows.tsv")}
    assert r["BLANK7"] == "yes" and r[S1] == "no"


def test_extra_negative_control_not_in_run_fails(tmp_path):
    code, _o, summary = run(tmp_path, make_snapshot(tmp_path, STD), project="TB",
                            extra_negative_control_ids="NOTHERE")
    assert code == 1 and "extra_negative_control_ids are not in run" in summary and "NOTHERE" in summary


def test_negative_control_from_other_project_is_loaded(tmp_path):
    ntc_ww = "NTC-WW-" + RUN_NAME
    data = [ds(S1, "TB", "ds.1"), ds(S2, "TB", "ds.2"), ds(ntc_ww, "Wastewater", "ds.3", reads=40),
            ds("WW-001", "Wastewater", "ds.4")]
    code, out, summary = run(tmp_path, make_snapshot(tmp_path, data), project="TB",
                             extra_negative_control_ids=ntc_ww)
    assert code == 0
    r = {x["entity:sample_id"]: x for x in rows(out / "sample_rows.tsv")}
    assert set(r) == {S1, S2, ntc_ww}
    assert r[ntc_ww]["negative_control"] == "yes" and r[ntc_ww]["basespace_project"] == "Wastewater"
    assert "loaded as a negative control from project 'Wastewater'" in summary
    assert [f[0] for f in fetch(out)] == [S1, S2, ntc_ww]


def test_negative_control_added_to_only_these_samples(tmp_path):
    data = STD + [ds("NEG-OTHER", "Other", "ds.9", reads=5)]
    code, out, _s = run(tmp_path, make_snapshot(tmp_path, data), only_these_samples=S1,
                        extra_negative_control_ids="NEG-OTHER")
    assert code == 0
    assert [x["entity:sample_id"] for x in rows(out / "sample_rows.tsv")] == [S1, "NEG-OTHER"]


def test_sample_sheet_id_equals_sample_id(tmp_path):
    sheet = v1_sheet([(NTC, NTC + "_AAAA_CCCC", "TB"), (S1, S1 + "_ACTTACTTCA_TCTGGAATTA", "TB"),
                      (S2, S2 + "_GGGG_TTTT", "TB")])
    code, out, _s = run(tmp_path, make_snapshot(tmp_path, STD, sheet), project="TB")
    assert code == 0
    for x in rows(out / "sample_rows.tsv"):
        assert x["sample_sheet_id"] == x["entity:sample_id"]


def test_control_prefix_is_case_insensitive(tmp_path):
    data = [ds("ntc-a", "P", "ds.1", reads=5), ds("NegMA01", "P", "ds.2", reads=5), ds("MA1", "P", "ds.3")]
    code, out, _s = run(tmp_path, make_snapshot(tmp_path, data), project="P")
    r = {x["entity:sample_id"]: x["negative_control"] for x in rows(out / "sample_rows.tsv")}
    assert r == {"ntc-a": "yes", "NegMA01": "yes", "MA1": "no"}


def test_incomplete_run(tmp_path):
    snap = make_snapshot(tmp_path, STD, STD_SHEET, status="Running")
    code, _o, summary = run(tmp_path, snap, project="TB")
    assert code == 1 and "not 'Complete'" in summary
    code, _o, summary = run(tmp_path, snap, project="TB", allow_incomplete_run="true")
    assert code == 0 and "allow_incomplete_run = true" in summary


def test_invalid_terra_name_fails(tmp_path):
    data = [ds("MA 01", "P", "ds.1")]
    code, _o, summary = run(tmp_path, make_snapshot(tmp_path, data), project="P")
    assert code == 1 and "characters Terra does not allow" in summary


def test_custom_table_name_headers(tmp_path):
    code, out, _s = run(tmp_path, make_snapshot(tmp_path, STD, STD_SHEET), project="TB", table_name="sample_test")
    assert code == 0
    assert (out / "sample_rows.tsv").read_text().startswith("entity:sample_test_id\t")
    assert (out / "membership.tsv").read_text().startswith("membership:sample_test_set_id\tsample_test\n")


def test_non_tb_pathogen_rejected(tmp_path):
    code, _o, summary = run(tmp_path, make_snapshot(tmp_path, STD, STD_SHEET), project="TB", pathogen="SC2")
    assert code == 1 and "pathogen must be one of TB" in summary


def test_real_example_samplesheet_parses():
    path = os.path.join(HERE, "fixtures", "SampleSheet_example_v1.csv")
    got = crs.parse_samplesheet(path)
    assert [g["sample_id"] for g in got] == ["NEGMAXXXXCoV", "SAMID1", "SAMIDI2"]


def test_embedded_copy_in_wdl_matches_script():
    sys.path.insert(0, os.path.join(HERE, "..", "tools"))
    import embed_scripts
    assert embed_scripts.check(), "Embedded script is stale: run python tools/embed_scripts.py"


def test_bcl_convert_common_fastq_type(tmp_path):
    data = [ds(S1, "TB", "ds.1", dtype="common.fastq"),
            ds("TB-blank", "TB", "ds.2", reads=50, dtype="common.fastq"),
            ds("x (BCL Convert)", "TB", "ds.4", dtype="common.files")]
    code, out, _s = run(tmp_path, make_snapshot(tmp_path, data), project="TB",
                        extra_negative_control_ids="TB-blank")
    assert code == 0
    r = {x["entity:sample_id"]: x for x in rows(out / "sample_rows.tsv")}
    assert set(r) == {S1, "TB-blank"} and r["TB-blank"]["negative_control"] == "yes"


def test_no_fastq_message_lists_types(tmp_path):
    data = [ds("X (BCL Convert)", "P", "ds.1", dtype="common.files")]
    code, _o, summary = run(tmp_path, make_snapshot(tmp_path, data), project="P")
    assert code == 1 and "common.files x1" in summary
