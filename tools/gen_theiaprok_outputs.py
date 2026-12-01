#!/usr/bin/env python3
"""
Writes the WDL lines in workflows/wf_masphl_tb_wgs.wdl that copy every
TheiaProk output into the data table (one column per output, same name as
Terra's default output mapping). Adapted from meg256/terra_automation
tools/gen_theiacov_outputs.py.

Input:  config/theiaprok_v<VERSION>_outputs.tsv  (type<TAB>name)
Output: the GENERATED blocks in workflows/wf_masphl_tb_wgs.wdl

  python tools/gen_theiaprok_outputs.py           update the workflow
  python tools/gen_theiaprok_outputs.py --check   exit 1 if out of date
  python tools/gen_theiaprok_outputs.py --from-wdl <phb checkout>/workflows/theiaprok/wf_theiaprok_illumina_pe.wdl --version 3.x.y
                                                  write a new outputs list (needs miniwdl)

Array outputs are skipped. Outputs whose names clash with loader columns are
skipped and listed.
"""
import os
import re
import sys

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
WORKFLOW = os.path.join(ROOT, "workflows", "wf_masphl_tb_wgs.wdl")
VERSION = "3.1.1"
OUTPUTS = os.path.join(ROOT, "config", "theiaprok_v%s_outputs.tsv" % VERSION)
CALL = "theiaprok_illumina_pe"

# columns written by the loader; TheiaProk must not overwrite them
RESERVED = {"accession", "sample_sheet_id", "batchid", "pathogen", "basespace_run_id",
            "basespace_run_name", "basespace_run_date", "basespace_project",
            "basespace_dataset_names", "basespace_reads_pf", "negative_control", "load_status",
            "loader_version", "read1", "read2", "basespace_read_pairs_fetched",
            "basespace_fetch_date"}


def load_outputs(path=OUTPUTS):
    outs, clashes = [], []
    with open(path) as fh:
        for line in fh:
            if not line.strip() or line.startswith("#"):
                continue
            typ, name = line.rstrip("\n").split("\t")
            if typ.startswith("Array"):
                continue
            if name in RESERVED:
                clashes.append(name)
                continue
            outs.append(name)
    return outs, clashes


def blocks(outs):
    cols = ["Array[String] theiaprok_columns = ["]
    cols += ['  "%s"%s' % (n, "," if i < len(outs) - 1 else "") for i, n in enumerate(outs)]
    cols.append("]")
    vals = ["Array[String] theiaprok_values = ["]
    vals += ['  "~{%s.%s}"%s' % (CALL, n, "," if i < len(outs) - 1 else "") for i, n in enumerate(outs)]
    vals.append("]")
    return {"theiaprok columns": cols, "theiaprok values": vals}


def render(text, outs):
    for key, lines in blocks(outs).items():
        pat = re.compile(r"(?P<indent>[ \t]*)# BEGIN GENERATED %s[^\n]*\n.*?[ \t]*# END GENERATED %s" % (key, key), re.S)
        m = pat.search(text)
        if not m:
            raise SystemExit("markers for '%s' not found in workflow" % key)
        ind = m.group("indent")
        body = "\n".join(ind + ln for ln in lines)
        new = ("%s# BEGIN GENERATED %s (tools/gen_theiaprok_outputs.py; do not edit by hand)\n%s\n%s# END GENERATED %s"
               % (ind, key, body, ind, key))
        text = text[:m.start()] + new + text[m.end():]
    return text


def from_wdl(path, version):
    import WDL
    wf = WDL.load(path).workflow
    out = os.path.join(ROOT, "config", "theiaprok_v%s_outputs.tsv" % version)
    with open(out, "w") as fh:
        fh.write("# TheiaProk_Illumina_PE_PHB v%s workflow outputs (type<TAB>name)\n" % version)
        for o in wf.outputs:
            fh.write("%s\t%s\n" % (o.type, o.name))
    print("wrote %s" % out)


def check():
    outs, _c = load_outputs()
    with open(WORKFLOW) as fh:
        text = fh.read()
    return render(text, outs) == text


def main():
    if "--from-wdl" in sys.argv:
        from_wdl(sys.argv[sys.argv.index("--from-wdl") + 1], sys.argv[sys.argv.index("--version") + 1])
        return 0
    if "--check" in sys.argv:
        ok = check()
        print("generated TheiaProk columns up to date" if ok else "generated TheiaProk columns are STALE")
        return 0 if ok else 1
    outs, clashes = load_outputs()
    if clashes:
        print("skipped (clash with loader columns): " + ", ".join(clashes))
    with open(WORKFLOW) as fh:
        text = fh.read()
    new = render(text, outs)
    if new != text:
        with open(WORKFLOW, "w") as fh:
            fh.write(new)
        print("updated workflows/wf_masphl_tb_wgs.wdl (%d columns)" % len(outs))
    else:
        print("workflow already up to date")
    return 0


if __name__ == "__main__":
    sys.exit(main())
