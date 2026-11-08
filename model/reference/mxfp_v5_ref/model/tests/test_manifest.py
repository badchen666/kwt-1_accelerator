"""Unit tests for scripts/verif/_manifest.py.

Targets the CLI surface used by ``scripts/verif/run_campaign.sh``:

  - --extra-json validation (valid dict, empty dict, non-dict, malformed)
  - manifest.json header schema (version, fields, extras pass-through)
  - seed_summary.csv shape (columns, dry-run cells, finalize counts)
  - record(--artifact) round-trip

The tests load ``_manifest.py`` by file path so they don't require it to
live on PYTHONPATH; that keeps the script in scripts/verif/ where the
shell wrapper expects it.
"""
from __future__ import annotations

import csv
import importlib.util
import json
import sys
from pathlib import Path

import pytest


REPO_ROOT = Path(__file__).resolve().parents[3]
MANIFEST_PATH = REPO_ROOT / "scripts" / "verif" / "_manifest.py"


@pytest.fixture(scope="module")
def manifest_mod():
    spec = importlib.util.spec_from_file_location("_manifest_under_test",
                                                  MANIFEST_PATH)
    mod = importlib.util.module_from_spec(spec)
    sys.modules["_manifest_under_test"] = mod
    spec.loader.exec_module(mod)
    return mod


def _init_argv(campaign_dir: Path, *, extra_json: str | None = None,
               name: str = "ut", kind: str = "unit",
               seeds: str = "0x1,0x2", shards: int = 1,
               tests: str = "decode") -> list:
    argv = [
        "init",
        "--campaign-dir", str(campaign_dir),
        "--name", name,
        "--kind", kind,
        "--seeds", seeds,
        "--shards", str(shards),
        "--tests", tests,
        "--repo-root", str(REPO_ROOT),
    ]
    if extra_json is not None:
        argv += ["--extra-json", extra_json]
    return argv


def _read_manifest(campaign_dir: Path) -> dict:
    return json.loads((campaign_dir / "manifest.json").read_text())


# ---------- schema invariants ----------

def test_schema_version_is_v2(manifest_mod):
    assert manifest_mod.SCHEMA_VERSION == 2


def test_seed_summary_columns_include_artifacts(manifest_mod):
    cols = manifest_mod.SEED_SUMMARY_COLUMNS
    assert cols[0] == "seed"
    assert "artifacts" in cols
    # Schema-stable order; if someone reorders columns downstream readers
    # will break, so freeze the tail too.
    assert cols[-1] == "artifacts"


# ---------- --extra-json behavior ----------

def test_extra_json_valid_dict_lands_in_manifest(manifest_mod, tmp_path):
    cdir = tmp_path / "valid"
    rc = manifest_mod.main(_init_argv(cdir, extra_json='{"k": "v", "n": 7}'))
    assert rc == 0
    payload = _read_manifest(cdir)
    # Values are str-cast for grep friendliness; recover them via ==.
    assert payload["extra"] == {"k": "v", "n": "7"}


def test_extra_json_empty_dict_records_empty_extra(manifest_mod, tmp_path):
    cdir = tmp_path / "empty"
    rc = manifest_mod.main(_init_argv(cdir, extra_json="{}"))
    assert rc == 0
    payload = _read_manifest(cdir)
    # init_campaign only emits 'extra' when a dict was passed; empty {} is
    # still a dict so it lands as an empty object in the manifest.
    assert payload.get("extra") == {}


def test_extra_json_malformed_returns_rc2(manifest_mod, tmp_path, capsys):
    cdir = tmp_path / "malformed"
    rc = manifest_mod.main(_init_argv(cdir, extra_json="{not-json}"))
    assert rc == 2
    err = capsys.readouterr().err
    assert "extra-json" in err
    assert not (cdir / "manifest.json").exists()


def test_extra_json_non_dict_returns_rc2(manifest_mod, tmp_path, capsys):
    cdir = tmp_path / "non_dict_str"
    rc = manifest_mod.main(_init_argv(cdir, extra_json='"a string"'))
    assert rc == 2
    assert "must be a JSON object" in capsys.readouterr().err
    assert not (cdir / "manifest.json").exists()


def test_extra_json_array_rejected(manifest_mod, tmp_path, capsys):
    cdir = tmp_path / "arr"
    rc = manifest_mod.main(_init_argv(cdir, extra_json="[1, 2, 3]"))
    assert rc == 2
    assert "must be a JSON object" in capsys.readouterr().err


# ---------- record + finalize round-trip ----------

def test_record_artifact_round_trip(manifest_mod, tmp_path):
    cdir = tmp_path / "rec"
    assert manifest_mod.main(_init_argv(cdir)) == 0

    rc = manifest_mod.main([
        "record",
        "--campaign-dir", str(cdir),
        "--seed", "0x1",
        "--test", "block_acc",
        "--shard-id", "0",
        "--shard-count", "4",
        "--rc", "0",
        "--wall-seconds", "12.5",
        "--artifact", "seed_1/block_acc__s0of4/precision_4096.csv",
        "--artifact", "seed_1/block_acc__s0of4/precision_4096_sweep.csv",
    ])
    assert rc == 0

    rows = list(csv.DictReader((cdir / "seed_summary.csv").open()))
    assert len(rows) == 1
    row = rows[0]
    assert row["seed"] == "0x1"
    assert row["test"] == "block_acc"
    assert row["rc"] == "0"
    # ';'-joined per schema.
    assert row["artifacts"] == (
        "seed_1/block_acc__s0of4/precision_4096.csv;"
        "seed_1/block_acc__s0of4/precision_4096_sweep.csv"
    )


def test_finalize_counts_pass_and_fail(manifest_mod, tmp_path):
    cdir = tmp_path / "fin"
    assert manifest_mod.main(_init_argv(cdir, seeds="0x1,0x2", tests="decode mul")) == 0

    # One PASS, one FAIL (rc!=0), one dry-run (rc empty -> skipped by counts).
    base = ["record", "--campaign-dir", str(cdir), "--seed", "0x1",
            "--shard-count", "1"]
    assert manifest_mod.main(base + ["--test", "decode", "--rc", "0",
                                     "--wall-seconds", "1.0"]) == 0
    assert manifest_mod.main(base + ["--test", "mul", "--rc", "1",
                                     "--wall-seconds", "0.5"]) == 0
    assert manifest_mod.main(["record", "--campaign-dir", str(cdir),
                              "--seed", "0x2", "--test", "decode",
                              "--shard-count", "1"]) == 0

    assert manifest_mod.main(["finalize", "--campaign-dir", str(cdir)]) == 0
    payload = _read_manifest(cdir)
    assert payload["pass_count"] == 1
    assert payload["fail_count"] == 1
    assert payload["error_count"] == 0
    assert payload["ended_at"]  # non-empty


def test_record_xml_failure_with_rc0_counted_as_fail(manifest_mod, tmp_path):
    """A simv that exits rc=0 but writes a results.xml with <failure> must
    still be counted as a failure by finalize_campaign.

    This is the exact bug observed in overnight_newarch_20260619_020029:
    cocotb's Makefile.sim does not inspect XML content, so make returns 0
    even when individual testcases fail. run_one_job in run_campaign.sh now
    escalates this to a non-zero rc, but _manifest.finalize must also count
    it correctly when reading seed_summary.csv. This test pins both the
    parse-from-XML hook in record_simv and the count-as-fail logic in
    finalize_campaign.
    """
    cdir = tmp_path / "xmlfail"
    assert manifest_mod.main(_init_argv(cdir)) == 0

    # Write a synthetic results.xml with one passing + one failing testcase.
    rxml = cdir / "fake_results.xml"
    rxml.write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<testsuites>\n'
        '  <testsuite name="block_acc">\n'
        '    <testcase name="t_pass" classname="x" />\n'
        '    <testcase name="t_fail" classname="x">\n'
        '      <failure message="rel-err breach" />\n'
        '    </testcase>\n'
        '  </testsuite>\n'
        '</testsuites>\n'
    )

    # Record with rc=0 (what cocotb 1.9 + Makefile.sim actually returns) and
    # let record_simv parse the XML for tests/fail/err counts.
    rc = manifest_mod.main([
        "record",
        "--campaign-dir", str(cdir),
        "--seed", "0x1",
        "--test", "block_acc",
        "--shard-id", "0", "--shard-count", "4",
        "--rc", "0",
        "--wall-seconds", "9.0",
        "--results-xml", str(rxml),
    ])
    assert rc == 0

    rows = list(csv.DictReader((cdir / "seed_summary.csv").open()))
    assert len(rows) == 1
    assert rows[0]["rc"] == "0"
    assert rows[0]["fail"] == "1"  # parsed from <failure
    assert rows[0]["err"]  == "0"
    assert rows[0]["tests"] == "2"

    # Add a clean PASS row so finalize has both kinds.
    assert manifest_mod.main([
        "record",
        "--campaign-dir", str(cdir),
        "--seed", "0x2",
        "--test", "block_acc",
        "--shard-count", "1",
        "--rc", "0",
        "--wall-seconds", "1.0",
    ]) == 0

    assert manifest_mod.main(["finalize", "--campaign-dir", str(cdir)]) == 0
    payload = _read_manifest(cdir)
    # The xml-failed row is counted as fail even though rc=0; the clean row
    # without XML (and rc=0) is counted as pass.
    assert payload["fail_count"] == 1, payload
    assert payload["pass_count"] == 1, payload
