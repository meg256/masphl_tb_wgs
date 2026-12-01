version 1.0

# TB QC tasks.
#
#   get_submission_info  Terra submission details for the running workflow:
#                        submitter, submission ID and date, method config and
#                        its Dockstore version, workflow inputs (tokens removed).
#                        Found from the gs:// path of any file this workflow wrote.
#   read_sample_set      Reads one sample set and its sample rows from the data
#                        table (standalone QC workflow).
#   tb_qc_report         QC rules and the three report files
#                        (logic in scripts/tb_qc_report.py, embedded below by
#                        tools/embed_scripts.py).
#
# get_submission_info and read_sample_set use FISS as the launching user's pet
# service account, like update_terra_table.

task get_submission_info {
  input {
    String any_output_path            # gs:// path of a file written by this workflow
    String terra_project
    String terra_workspace
    Boolean require_submitter = true  # fail if the submitter can't be found
    String firecloud_version = "0.16.41"
    String docker = "python:3.12-slim"
  }
  command <<<
    set -euo pipefail
    if ! python3 -c "import firecloud" 2>/dev/null; then
      pip install --quiet --no-cache-dir "firecloud==~{firecloud_version}"
    fi

    python3 <<'PYEOF'
    import json, re, sys
    from firecloud import api as fapi

    ns, ws = "~{terra_project}", "~{terra_workspace}"
    path = "~{any_output_path}"
    uuid = r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"
    m = re.search(r"/submissions/(?:[^/]+/)?(" + uuid + r")/([^/]+)/(" + uuid + r")/", path)

    info = {"submitter": "", "submission_id": "", "submission_date": "", "terra_workflow_id": "",
            "terra_workflow_name": "", "method_configuration": "", "method_source": "",
            "method_path": "", "method_version": "", "submission_comment": "",
            "call_caching": "", "submission_lookup_errors": ""}
    errors, inputs = [], {}
    if not m:
        errors.append("no Terra submission ID in path " + path)
    else:
        sub, wf_name, wf_id = m.groups()
        info.update(submission_id=sub, terra_workflow_name=wf_name, terra_workflow_id=wf_id)
        try:
            r = fapi.get_submission(ns, ws, sub)
            if r.ok:
                j = r.json()
                info["submitter"] = j.get("submitter", "")
                info["submission_date"] = j.get("submissionDate", "")
                info["submission_comment"] = j.get("userComment", "") or ""
                info["call_caching"] = str(j.get("useCallCache", ""))
                cns, cname = j.get("methodConfigurationNamespace", ""), j.get("methodConfigurationName", "")
                info["method_configuration"] = cns + "/" + cname
                rc = fapi.get_workspace_config(ns, ws, cns, cname)
                if rc.ok:
                    meth = rc.json().get("methodRepoMethod", {})
                    info["method_source"] = meth.get("sourceRepo", "")
                    info["method_path"] = meth.get("methodPath", "")
                    info["method_version"] = str(meth.get("methodVersion", ""))
                else:
                    errors.append("method config lookup HTTP %s" % rc.status_code)
            else:
                errors.append("submission lookup HTTP %s" % r.status_code)
        except Exception as e:
            errors.append("submission lookup error: %s" % e)
        try:
            r = fapi.get_workflow_metadata(ns, ws, sub, wf_id)
            if r.ok:
                inputs = {k: v for k, v in r.json().get("inputs", {}).items()
                          if "token" not in k.lower() and "password" not in k.lower()}
            else:
                errors.append("workflow metadata HTTP %s" % r.status_code)
        except Exception as e:
            errors.append("workflow metadata error: %s" % e)

    info["submission_lookup_errors"] = "; ".join(errors)
    with open("submission_info.tsv", "w") as fh:
        for k, v in info.items():
            fh.write("%s\t%s\n" % (k, str(v).replace("\t", " ").replace("\n", " ")))
    with open("workflow_inputs.json", "w") as fh:
        json.dump(inputs, fh, indent=2, sort_keys=True)
    with open("SUBMITTER", "w") as fh:
        fh.write(info["submitter"])
    print(open("submission_info.tsv").read())
    if "~{require_submitter}" == "true" and not info["submitter"]:
        sys.exit("ERROR: could not find the Terra submitter: " + info["submission_lookup_errors"])
    PYEOF
  >>>
  output {
    String submitter = read_string("SUBMITTER")
    File submission_info_tsv = "submission_info.tsv"
    File workflow_inputs_json = "workflow_inputs.json"
  }
  runtime {
    docker: docker
    memory: "1 GB"
    cpu: 1
    disks: "local-disk 10 SSD"
    preemptible: 1
    maxRetries: 1
  }
}

task read_sample_set {
  input {
    String terra_project
    String terra_workspace
    String sample_set_name
    String table_name = "sample"
    String firecloud_version = "0.16.41"
    String docker = "python:3.12-slim"
  }
  command <<<
    set -euo pipefail
    if ! python3 -c "import firecloud" 2>/dev/null; then
      pip install --quiet --no-cache-dir "firecloud==~{firecloud_version}"
    fi

    python3 <<'PYEOF'
    import csv, json, sys
    from firecloud import api as fapi

    ns, ws, table, set_name = "~{terra_project}", "~{terra_workspace}", "~{table_name}", "~{sample_set_name}"

    def die(msg, r=None):
        sys.stderr.write("ERROR: " + msg + "\n")
        if r is not None:
            sys.stderr.write("HTTP %s: %s\n" % (r.status_code, r.text[:2000]))
        sys.exit(1)

    r = fapi.get_entity(ns, ws, table + "_set", set_name)
    if not r.ok:
        die("could not read %s_set '%s'" % (table, set_name), r)
    members = r.json().get("attributes", {}).get(table + "s", {}).get("items", [])
    names = [m["entityName"] for m in members]
    if not names:
        die("sample set '%s' has no members" % set_name)

    def flat(v):
        if isinstance(v, dict):
            v = v.get("items", v)
        if isinstance(v, (list, dict)):
            v = json.dumps(v)
        return str(v).replace("\t", " ").replace("\r", " ").replace("\n", " ")

    rows, cols = {}, []
    for n in names:
        r = fapi.get_entity(ns, ws, table, n)
        if not r.ok:
            die("could not read %s '%s'" % (table, n), r)
        attrs = r.json().get("attributes", {})
        rows[n] = {k: flat(v) for k, v in attrs.items()}
        for k in attrs:
            if k not in cols:
                cols.append(k)

    with open("samples.tsv", "w", newline="") as fh:
        w = csv.writer(fh, delimiter="\t", lineterminator="\n", quoting=csv.QUOTE_NONE, escapechar="\\")
        w.writerow(["entity:%s_id" % table] + cols)
        for n in names:
            w.writerow([n] + [rows[n].get(c, "") for c in cols])

    def lists(col, prefix):
        with open(prefix + "_ids.txt", "w") as fi, open(prefix + "_paths.txt", "w") as fp:
            for n in names:
                p = rows[n].get(col, "")
                if p.startswith("gs://"):
                    fi.write(n + "\n")
                    fp.write(p + "\n")

    lists("tbp_parser_lims_report_csv", "lims")
    lists("tbp_parser_coverage_report", "coverage")
    print("%d sample(s) read from %s_set %s" % (len(names), table, set_name))
    PYEOF
  >>>
  output {
    File samples_tsv = "samples.tsv"
    Array[String] lims_sample_ids = read_lines("lims_ids.txt")
    Array[String] lims_paths = read_lines("lims_paths.txt")
    Array[String] coverage_sample_ids = read_lines("coverage_ids.txt")
    Array[String] coverage_paths = read_lines("coverage_paths.txt")
  }
  runtime {
    docker: docker
    memory: "2 GB"
    cpu: 1
    disks: "local-disk 10 SSD"
    preemptible: 1
    maxRetries: 1
  }
}

task tb_qc_report {
  input {
    File samples_tsv                  # sample rows (entity:<table>_id first)
    File? metrics_tsv                 # TheiaProk outputs, same first column
    Array[String] lims_sample_ids
    Array[File] lims_files            # same order as lims_sample_ids
    Array[String] coverage_sample_ids
    Array[File] coverage_files        # same order as coverage_sample_ids
    Array[Array[String]] run_info = []  # [field, value] pairs for the run record
    File? submission_info_tsv
    String set_name
    String table_name = "sample"
    String control_id_regex = "^(NEG|NTC)"
    String? extra_negative_control_ids
    Float min_est_coverage_raw = 40
    Float min_combined_mean_q_raw = 30
    Float min_genome_percent_coverage = 80
    Float contigs_warning_at = 200
    Float min_pct_gene_targets_full_coverage = 70
    String expected_gambit_taxon = "Mycobacterium tuberculosis"
    String expected_tbp_parser_docker
    String expected_theiaprok_version
    String docker = "python:3.12-slim"
  }
  command <<<
    set -euo pipefail

    cat > tb_qc_report.py <<'PYEOF'
    # BEGIN EMBEDDED scripts/tb_qc_report.py (generated by tools/embed_scripts.py; do not edit here)
    #!/usr/bin/env python3
    """
    tb_qc_report.py -- QC and reports for one TB sample set.
    
    Inputs
      --samples        TSV, one row per sample. First column entity:<table>_id or
                       sample_id. Used columns: accession, negative_control,
                       basespace_run_id, basespace_run_name, load_status, and any
                       TheiaProk columns listed in METRIC_COLUMNS.
      --metrics        optional TSV of TheiaProk outputs (same first column);
                       values here replace values in --samples.
      --lims-list      TSV, no header: sample_id <tab> local path of LIMS csv
      --coverage-list  TSV, no header: sample_id <tab> local path of
                       percent_gene_coverage csv
      --run-info       TSV, no header: field <tab> value (copied to the run record)
      thresholds and expected versions: see the argument list in main()
    
    Outputs (in --out-dir)
      <set>.tb_lims_reports.csv  every LIMS report row, values unchanged,
                                 negative controls last
      <set>.tb_qc_report.csv     one row per sample: QC values and checks, LIMS ID
                                 and drug target results, per-gene coverage,
                                 negative controls last
      <set>.tb_run_record.csv    field,value: run info, thresholds, versions,
                                 counts, md5 of inputs and reports
      qc_table_rows.tsv          QC columns to write back to the data table
      qc_summary.txt             short text summary
    
    QC rules (sample passes only if every rule passes; negative controls are
    reported but not evaluated):
      est_coverage_raw >= min, combined_mean_q_raw > min,
      gambit_predicted_taxon == expected taxon,
      tbp_parser_genome_percent_coverage >= min,
      LIMS report present, M_DST_A01_ID reports MTB complex DNA detected,
      INH/RIF/PZA/EMB results are known values other than "Pending Retest",
      tbp-parser docker and TheiaProk version match the expected ones.
    Warnings only: number_contigs >= limit, percent of gene targets with 100%
    coverage (at tbp-parser min depth, default 10x) below the given threshold.
    
    Standard library only. Embedded in tasks/task_tb_qc_report.wdl by
    tools/embed_scripts.py; edit this file, then re-run the embed tool.
    """
    
    import argparse
    import csv
    import datetime
    import hashlib
    import os
    import re
    import sys
    
    SCRIPT_VERSION = "0.1.0"
    
    MISSING = {"", "none", "null", "na", "n/a"}
    
    METRIC_COLUMNS = [
        "est_coverage_raw", "combined_mean_q_raw", "gambit_predicted_taxon", "number_contigs",
        "tbp_parser_genome_percent_coverage", "read_screen_raw", "read_screen_clean",
        "theiaprok_illumina_pe_version", "tbp_parser_version", "tbp_parser_docker",
        "tbp_parser_lims_report_csv", "tbp_parser_coverage_report",
    ]
    
    ID_COLUMN = "M_DST_A01_ID"
    LINEAGE_COLUMN = "M_DST_O01_Lineage"
    
    # drug -> (LIMS column, LIMS column letter, genes, accepted results)
    DRUGS = [
        ("INH", "M_DST_B01_INH", "B", ["katG", "fabG1", "inhA"], "isoniazid"),
        ("RIF", "M_DST_D01_RIF", "D", ["rpoB"], "rifampin"),
        ("PZA", "M_DST_E01_PZA", "E", ["pncA"], "pyrazinamide"),
        ("EMB", "M_DST_F01_EMB", "F", ["embA", "embB"], "ethambutol"),
    ]
    
    
    def accepted_results(abbr, name):
        """Results that count as 'drug target passed' (SOP result table)."""
        if abbr == "RIF":
            vals = ["Predicted susceptibility to rifampin",
                    "Predicted resistance to rifampin",
                    "Predicted low-level resistance to rifampin. May test susceptible by phenotypic methods",
                    "The detected mutation(s) have uncertain significance. Resistance to rifampin cannot be ruled out"]
        else:
            vals = ["No mutations associated with resistance to %s detected" % name,
                    "Mutation(s) associated with resistance to %s detected" % name,
                    "The detected mutation(s) have uncertain significance. Resistance to %s cannot be ruled out" % name]
        return {norm_text(v) for v in vals}
    
    
    FAILED_RESULTS = {"pending retest"}
    
    
    def norm_text(s):
        return re.sub(r"\s+", " ", (s or "").strip()).rstrip(".").lower()
    
    
    def is_missing(v):
        return v is None or str(v).strip().lower() in MISSING
    
    
    def to_float(v):
        if is_missing(v):
            return None
        try:
            return float(str(v).strip())
        except ValueError:
            return None
    
    
    def fmt(x):
        if x is None:
            return ""
        if isinstance(x, float):
            return ("%.2f" % x).rstrip("0").rstrip(".")
        return str(x)
    
    
    def md5(path):
        h = hashlib.md5()
        with open(path, "rb") as fh:
            for chunk in iter(lambda: fh.read(1 << 20), b""):
                h.update(chunk)
        return h.hexdigest()
    
    
    # --------------------------------------------------------------------------
    # Readers
    # --------------------------------------------------------------------------
    
    def read_table(path):
        """TSV with entity:<x>_id or sample_id first -> (ordered ids, {id: row})."""
        with open(path, newline="", encoding="utf-8-sig") as fh:
            reader = csv.reader(fh, delimiter="\t", quoting=csv.QUOTE_NONE)
            rows = [r for r in reader if r]
        if not rows:
            return [], {}
        header = rows[0]
        header[0] = "sample_id"
        ids, out = [], {}
        for r in rows[1:]:
            rec = dict(zip(header, r + [""] * (len(header) - len(r))))
            sid = rec["sample_id"]
            if sid not in out:
                ids.append(sid)
            out[sid] = rec
        return ids, out
    
    
    def read_pairs(path):
        out = []
        if not path or not os.path.exists(path):
            return out
        with open(path) as fh:
            for line in fh:
                line = line.rstrip("\n")
                if not line.strip():
                    continue
                parts = line.split("\t")
                if len(parts) < 2:
                    raise SystemExit("ERROR: bad line in %s: %r" % (path, line))
                out.append((parts[0], parts[1]))
        return out
    
    
    def read_lims(path):
        with open(path, newline="", encoding="utf-8-sig") as fh:
            reader = csv.DictReader(fh)
            header = list(reader.fieldnames or [])
            rows = [r for r in reader if any((v or "").strip() for v in r.values())]
        return header, rows
    
    
    def read_coverage(path):
        """percent_gene_coverage.csv -> {gene: percent} (WGS or tNGS layout)."""
        cov = {}
        with open(path, newline="", encoding="utf-8-sig") as fh:
            reader = csv.DictReader(fh)
            col = None
            for c in ("Percent_Coverage", "Coverage_Breadth_reportableQC_region"):
                if c in (reader.fieldnames or []):
                    col = c
                    break
            if col is None:
                raise SystemExit("ERROR: no percent coverage column in %s" % path)
            for r in reader:
                gene = (r.get("Gene") or "").strip()
                if gene:
                    cov[gene] = to_float(r.get(col))
        return cov
    
    
    # --------------------------------------------------------------------------
    # QC
    # --------------------------------------------------------------------------
    
    def is_control(sid, rec, regex, extra):
        flag = (rec.get("negative_control") or "").strip().lower()
        if flag in ("yes", "true"):
            return True
        if re.match(regex, sid, re.IGNORECASE) or re.match(regex, rec.get("accession") or "", re.IGNORECASE):
            return True
        return sid in extra or (rec.get("accession") or "") in extra
    
    
    def id_detected(value):
        parts = [p.strip() for p in (value or "").split(";") if p.strip()]
        if not parts:
            return False
        for p in parts:
            t = norm_text(p)
            if "not detected" in t or not re.match(r"^dna of mycobacterium .+ detected$", t):
                return False
        return True
    
    
    def evaluate(sid, rec, lims_row, coverage, opts):
        """Return an ordered dict of report values for one sample."""
        fails, warns = [], []
        out = {}
    
        def numeric(col, label, ok, rule):
            v = to_float(rec.get(col))
            out[col] = fmt(v) if v is not None else (rec.get(col) or "")
            if v is None:
                out[label] = "FAIL"
                fails.append("%s missing" % col)
            elif ok(v):
                out[label] = "PASS"
            else:
                out[label] = "FAIL"
                fails.append("%s %s (%s)" % (col, fmt(v), rule))
    
        numeric("est_coverage_raw", "est_coverage_raw_check",
                lambda v: v >= opts.min_est_coverage, "min %s" % fmt(opts.min_est_coverage))
        numeric("combined_mean_q_raw", "combined_mean_q_raw_check",
                lambda v: v > opts.min_mean_q, "must be > %s" % fmt(opts.min_mean_q))
    
        taxon = (rec.get("gambit_predicted_taxon") or "").strip()
        out["gambit_predicted_taxon"] = taxon
        if norm_text(taxon) == norm_text(opts.expected_taxon):
            out["gambit_predicted_taxon_check"] = "PASS"
        else:
            out["gambit_predicted_taxon_check"] = "FAIL"
            fails.append("gambit_predicted_taxon '%s' (expected '%s')" % (taxon or "missing", opts.expected_taxon))
    
        contigs = to_float(rec.get("number_contigs"))
        out["number_contigs"] = fmt(int(contigs)) if contigs is not None else ""
        if contigs is None:
            out["number_contigs_check"] = "NA"
        elif contigs >= opts.contigs_warning_at:
            out["number_contigs_check"] = "WARN"
            warns.append("number_contigs %d (>= %s)" % (contigs, fmt(opts.contigs_warning_at)))
        else:
            out["number_contigs_check"] = "OK"
    
        numeric("tbp_parser_genome_percent_coverage", "tbp_parser_genome_percent_coverage_check",
                lambda v: v >= opts.min_genome_percent_coverage,
                "min %s" % fmt(opts.min_genome_percent_coverage))
    
        # gene target coverage from percent_gene_coverage.csv
        if coverage:
            vals = [v for v in coverage.values() if v is not None]
            full = sum(1 for v in vals if v >= 100.0)
            pct = 100.0 * full / len(vals) if vals else 0.0
            out["gene_targets_total"] = str(len(vals))
            out["gene_targets_100pct_coverage"] = str(full)
            out["pct_gene_targets_100pct_coverage"] = fmt(pct)
            if pct < opts.min_pct_gene_targets_full_coverage:
                out["pct_gene_targets_100pct_coverage_check"] = "WARN"
                warns.append("%s%% of gene targets at 100%% coverage (< %s%%)"
                             % (fmt(pct), fmt(opts.min_pct_gene_targets_full_coverage)))
            else:
                out["pct_gene_targets_100pct_coverage_check"] = "OK"
        else:
            out["gene_targets_total"] = ""
            out["gene_targets_100pct_coverage"] = ""
            out["pct_gene_targets_100pct_coverage"] = ""
            out["pct_gene_targets_100pct_coverage_check"] = "NA"
            warns.append("no gene coverage report")
    
        # LIMS report
        out["lims_report_found"] = "yes" if lims_row is not None else "no"
        lims = lims_row or {}
        if lims_row is None:
            fails.append("no tbp-parser LIMS report")
        out[ID_COLUMN] = lims.get(ID_COLUMN, "")
        if lims_row is None:
            out["id_check"] = "NA"
        elif id_detected(lims.get(ID_COLUMN)):
            out["id_check"] = "PASS"
        else:
            out["id_check"] = "FAIL"
            fails.append("%s: '%s'" % (ID_COLUMN, lims.get(ID_COLUMN, "missing")))
    
        for abbr, col, letter, genes, name in DRUGS:
            val = lims.get(col, "")
            out[col] = val
            label = "%s_check" % abbr
            if lims_row is None:
                out[label] = "NA"
            elif col not in lims:
                out[label] = "FAIL"
                fails.append("%s column missing from LIMS report" % col)
            elif norm_text(val) in FAILED_RESULTS:
                out[label] = "FAIL"
                fails.append("%s: %s" % (abbr, val))
            elif norm_text(val) in accepted_results(abbr, name):
                out[label] = "PASS"
            else:
                out[label] = "FAIL"
                fails.append("%s: unrecognized result '%s'" % (abbr, val))
            for gcol in opts.gene_columns.get(letter, []):
                out[gcol] = lims.get(gcol, "")
            for g in genes:
                out["coverage_%s" % g] = fmt(coverage.get(g)) if coverage else ""
    
        out[LINEAGE_COLUMN] = lims.get(LINEAGE_COLUMN, "")
    
        # versions
        for col in ("theiaprok_illumina_pe_version", "tbp_parser_version", "tbp_parser_docker",
                    "read_screen_raw", "read_screen_clean"):
            out[col] = rec.get(col, "")
        docker = (rec.get("tbp_parser_docker") or "").strip()
        if opts.expected_tbp_parser_docker and lims_row is not None and docker != opts.expected_tbp_parser_docker:
            fails.append("tbp_parser_docker '%s' (expected '%s')" % (docker or "missing", opts.expected_tbp_parser_docker))
        tp = (rec.get("theiaprok_illumina_pe_version") or "").strip()
        if opts.expected_theiaprok_version and opts.expected_theiaprok_version not in tp:
            fails.append("theiaprok_illumina_pe_version '%s' (expected %s)" % (tp or "missing", opts.expected_theiaprok_version))
    
        out["tbp_parser_lims_report_csv"] = rec.get("tbp_parser_lims_report_csv", "")
        out["tbp_parser_coverage_report"] = rec.get("tbp_parser_coverage_report", "")
        return out, fails, warns
    
    
    # --------------------------------------------------------------------------
    # Main
    # --------------------------------------------------------------------------
    
    def build(opts):
        ids, samples = read_table(opts.samples)
        if opts.metrics:
            _m_ids, metrics = read_table(opts.metrics)
            for sid, m in metrics.items():
                if sid not in samples:
                    ids.append(sid)
                    samples[sid] = {"sample_id": sid}
                for k, v in m.items():
                    if k != "sample_id" and not is_missing(v):
                        samples[sid][k] = v
        if not ids:
            raise SystemExit("ERROR: no samples in %s" % opts.samples)
    
        extra = {x.strip() for x in (opts.extra_negative_control_ids or "").split(",") if x.strip()}
        lims_files = dict(read_pairs(opts.lims_list))
        cov_files = dict(read_pairs(opts.coverage_list))
    
        lims_header, lims_rows, header_sets = [], {}, set()
        for sid, path in lims_files.items():
            header, rows = read_lims(path)
            header_sets.add(tuple(header))
            for h in header:
                if h not in lims_header:
                    lims_header.append(h)
            lims_rows[sid] = rows
    
        # LIMS gene columns per drug letter, in LIMS header order
        opts.gene_columns = {}
        for _abbr, _col, letter, _genes, _name in DRUGS:
            opts.gene_columns[letter] = [h for h in lims_header if h.startswith("M_DST_%s" % letter)
                                         and not h.startswith("M_DST_%s01" % letter)]
    
        report, problems = [], []
        for sid in ids:
            rec = samples[sid]
            control = is_control(sid, rec, opts.control_regex, extra)
            lims = lims_rows.get(sid)
            if lims is not None and len(lims) != 1:
                problems.append("%s: LIMS report has %d data rows (expected 1)" % (sid, len(lims)))
            coverage = read_coverage(cov_files[sid]) if sid in cov_files else {}
            vals, fails, warns = evaluate(sid, rec, lims[0] if lims else None, coverage, opts)
            load_status = rec.get("load_status", "")
            if load_status and load_status != "loaded":
                fails.insert(0, "load_status %s" % load_status)
            if control:
                status = "NEG_CONTROL"
            else:
                status = "FAIL" if fails else "PASS"
            row = {
                "sample_id": sid,
                "accession": rec.get("accession") or sid,
                "basespace_run_name": rec.get("basespace_run_name", ""),
                "basespace_run_id": rec.get("basespace_run_id", ""),
                "negative_control": "yes" if control else "no",
                "load_status": load_status,
                "qc_status": status,
                "qc_fail_reasons": "" if control else "; ".join(fails),
                "qc_warnings": "" if control else "; ".join(warns),
            }
            row.update(vals)
            report.append(row)
    
        report.sort(key=lambda r: (r["negative_control"] == "yes", r["sample_id"]))
        return report, lims_header, lims_rows, lims_files, cov_files, header_sets, problems
    
    
    def write_csv(path, header, rows):
        with open(path, "w", newline="") as fh:
            w = csv.DictWriter(fh, fieldnames=header, extrasaction="ignore", lineterminator="\n")
            w.writeheader()
            for r in rows:
                w.writerow(r)
    
    
    def main(argv=None):
        p = argparse.ArgumentParser(description="QC and reports for one TB sample set")
        p.add_argument("--samples", required=True)
        p.add_argument("--metrics", default="")
        p.add_argument("--lims-list", default="")
        p.add_argument("--coverage-list", default="")
        p.add_argument("--run-info", default="")
        p.add_argument("--set-name", required=True)
        p.add_argument("--table-name", default="sample")
        p.add_argument("--out-dir", required=True)
        p.add_argument("--control-regex", default=r"^(NEG|NTC)")
        p.add_argument("--extra-negative-control-ids", default="")
        p.add_argument("--min-est-coverage", type=float, default=40.0)
        p.add_argument("--min-mean-q", type=float, default=30.0)
        p.add_argument("--min-genome-percent-coverage", type=float, default=80.0)
        p.add_argument("--contigs-warning-at", type=float, default=200.0)
        p.add_argument("--min-pct-gene-targets-full-coverage", type=float, default=70.0)
        p.add_argument("--expected-taxon", default="Mycobacterium tuberculosis")
        p.add_argument("--expected-tbp-parser-docker", default="")
        p.add_argument("--expected-theiaprok-version", default="")
        opts = p.parse_args(argv)
    
        os.makedirs(opts.out_dir, exist_ok=True)
        safe_set = re.sub(r"[^A-Za-z0-9._-]", "_", opts.set_name)
        report, lims_header, lims_rows, lims_files, cov_files, header_sets, problems = build(opts)
    
        # LIMS aggregate: samples with a report, report order (controls last)
        lims_out = os.path.join(opts.out_dir, "%s.tb_lims_reports.csv" % safe_set)
        agg = []
        for r in report:
            agg.extend(lims_rows.get(r["sample_id"], []))
        write_csv(lims_out, lims_header or ["MDL sample accession numbers"], agg)
    
        # full QC report
        qc_out = os.path.join(opts.out_dir, "%s.tb_qc_report.csv" % safe_set)
        header = []
        for r in report:
            for k in r:
                if k not in header:
                    header.append(k)
        write_csv(qc_out, header, report)
    
        # table write-back
        today = datetime.date.today().isoformat()
        with open(os.path.join(opts.out_dir, "qc_table_rows.tsv"), "w", newline="") as fh:
            w = csv.writer(fh, delimiter="\t", lineterminator="\n")
            w.writerow(["entity:%s_id" % opts.table_name, "tb_qc_status", "tb_qc_fail_reasons",
                        "tb_qc_warnings", "tb_pct_gene_targets_100pct_coverage", "tb_qc_date",
                        "tb_qc_script_version"])
            for r in report:
                w.writerow([r["sample_id"], r["qc_status"], r["qc_fail_reasons"], r["qc_warnings"],
                            r["pct_gene_targets_100pct_coverage"], today, SCRIPT_VERSION])
    
        # run record
        n = len(report)
        controls = [r for r in report if r["negative_control"] == "yes"]
        passed = [r for r in report if r["qc_status"] == "PASS"]
        failed = [r for r in report if r["qc_status"] == "FAIL"]
        record = [("record_created_utc", datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")),
                  ("qc_script_version", SCRIPT_VERSION),
                  ("sample_set", opts.set_name)]
        record += read_pairs(opts.run_info)
        record += [
            ("threshold_min_est_coverage_raw", fmt(opts.min_est_coverage)),
            ("threshold_combined_mean_q_raw_greater_than", fmt(opts.min_mean_q)),
            ("threshold_min_tbp_parser_genome_percent_coverage", fmt(opts.min_genome_percent_coverage)),
            ("expected_gambit_predicted_taxon", opts.expected_taxon),
            ("warning_number_contigs_at_or_above", fmt(opts.contigs_warning_at)),
            ("warning_pct_gene_targets_100pct_coverage_below", fmt(opts.min_pct_gene_targets_full_coverage)),
            ("expected_tbp_parser_docker", opts.expected_tbp_parser_docker),
            ("expected_theiaprok_version", opts.expected_theiaprok_version),
            ("negative_control_regex", opts.control_regex),
            ("extra_negative_control_ids", opts.extra_negative_control_ids),
            ("observed_theiaprok_versions", "; ".join(sorted({r["theiaprok_illumina_pe_version"] for r in report if r["theiaprok_illumina_pe_version"]}))),
            ("observed_tbp_parser_versions", "; ".join(sorted({r["tbp_parser_version"] for r in report if r["tbp_parser_version"]}))),
            ("observed_tbp_parser_dockers", "; ".join(sorted({r["tbp_parser_docker"] for r in report if r["tbp_parser_docker"]}))),
            ("samples_total", str(n)),
            ("samples_negative_control", str(len(controls))),
            ("samples_pass", str(len(passed))),
            ("samples_fail", str(len(failed))),
            ("negative_control_ids", "; ".join(r["sample_id"] for r in controls)),
            ("failed_sample_ids", "; ".join(r["sample_id"] for r in failed)),
            ("lims_reports_found", str(len(lims_files))),
            ("lims_report_headers_identical", "yes" if len(header_sets) <= 1 else "no"),
            ("problems", "; ".join(problems)),
            ("md5_" + os.path.basename(lims_out), md5(lims_out)),
            ("md5_" + os.path.basename(qc_out), md5(qc_out)),
        ]
        for r in report:
            sid = r["sample_id"]
            if sid in lims_files:
                record.append(("md5_lims_report:" + sid, md5(lims_files[sid])))
            if sid in cov_files:
                record.append(("md5_coverage_report:" + sid, md5(cov_files[sid])))
        rec_out = os.path.join(opts.out_dir, "%s.tb_run_record.csv" % safe_set)
        with open(rec_out, "w", newline="") as fh:
            w = csv.writer(fh, lineterminator="\n")
            w.writerow(["field", "value"])
            w.writerows(record)
    
        summary = ["TB QC report for %s" % opts.set_name,
                   "samples %d: pass %d, fail %d, negative controls %d"
                   % (n, len(passed), len(failed), len(controls)),
                   "LIMS reports aggregated: %d" % len(agg)]
        for r in failed:
            summary.append("FAIL %s: %s" % (r["sample_id"], r["qc_fail_reasons"]))
        for r in report:
            if r["qc_warnings"]:
                summary.append("WARN %s: %s" % (r["sample_id"], r["qc_warnings"]))
        for prob in problems:
            summary.append("PROBLEM %s" % prob)
        text = "\n".join(summary) + "\n"
        with open(os.path.join(opts.out_dir, "qc_summary.txt"), "w") as fh:
            fh.write(text)
        sys.stdout.write(text)
        return 0
    
    
    if __name__ == "__main__":
        sys.exit(main())
    # END EMBEDDED scripts/tb_qc_report.py
    PYEOF

    if [ "$(wc -l < '~{write_lines(lims_sample_ids)}')" -ne "$(wc -l < '~{write_lines(lims_files)}')" ]; then
      echo "ERROR: lims_sample_ids and lims_files differ in length" >&2; exit 1
    fi
    if [ "$(wc -l < '~{write_lines(coverage_sample_ids)}')" -ne "$(wc -l < '~{write_lines(coverage_files)}')" ]; then
      echo "ERROR: coverage_sample_ids and coverage_files differ in length" >&2; exit 1
    fi
    paste '~{write_lines(lims_sample_ids)}' '~{write_lines(lims_files)}' > lims_list.tsv
    paste '~{write_lines(coverage_sample_ids)}' '~{write_lines(coverage_files)}' > coverage_list.tsv

    cat '~{write_tsv(run_info)}' > run_info.tsv
    if [ -n '~{default="" submission_info_tsv}' ]; then
      cat '~{default="" submission_info_tsv}' >> run_info.tsv
    fi

    python3 tb_qc_report.py \
      --samples '~{samples_tsv}' \
      ~{"--metrics '" + metrics_tsv + "'"} \
      --lims-list lims_list.tsv \
      --coverage-list coverage_list.tsv \
      --run-info run_info.tsv \
      --set-name '~{set_name}' \
      --table-name '~{table_name}' \
      --out-dir out \
      --control-regex '~{control_id_regex}' \
      --extra-negative-control-ids '~{default="" extra_negative_control_ids}' \
      --min-est-coverage ~{min_est_coverage_raw} \
      --min-mean-q ~{min_combined_mean_q_raw} \
      --min-genome-percent-coverage ~{min_genome_percent_coverage} \
      --contigs-warning-at ~{contigs_warning_at} \
      --min-pct-gene-targets-full-coverage ~{min_pct_gene_targets_full_coverage} \
      --expected-taxon '~{expected_gambit_taxon}' \
      --expected-tbp-parser-docker '~{expected_tbp_parser_docker}' \
      --expected-theiaprok-version '~{expected_theiaprok_version}'
  >>>
  output {
    File lims_reports_csv = glob("out/*.tb_lims_reports.csv")[0]
    File qc_report_csv = glob("out/*.tb_qc_report.csv")[0]
    File run_record_csv = glob("out/*.tb_run_record.csv")[0]
    File qc_table_rows_tsv = "out/qc_table_rows.tsv"
    File qc_summary = "out/qc_summary.txt"
  }
  runtime {
    docker: docker
    memory: "2 GB"
    cpu: 1
    disks: "local-disk 20 SSD"
    preemptible: 1
  }
}
