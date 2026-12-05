"""contextcap-mcp.py が ocr.sqlite に書けないこと（docs/invariants.md の M 節）。

    uv run --with pytest --with hypothesis --with "mcp>=2.3,<3" pytest -q scripts/invariants/test_mcp_readonly.py

実 DB は開かない。一時ディレクトリに OCRStore と同じ形の空の DB を作り、CONTEXTCAP_OCR_DB で向ける。
"""

import importlib.util
import os
import re
import sqlite3
import sys
from pathlib import Path

import pytest
from hypothesis import given, settings, strategies as st

REPO = Path(__file__).resolve().parents[2]
SCHEMA = re.search(r'static let schema = """\n(.*?)\n    """', (REPO / "macos/Sources/ContextCap/OCRStore.swift").read_text(), re.S).group(1)


@pytest.fixture(scope="module")
def mcp(tmp_path_factory):
    db = tmp_path_factory.mktemp("mcp") / "ocr.sqlite"
    con = sqlite3.connect(db)
    con.executescript(SCHEMA)
    con.execute("PRAGMA user_version = 2")
    con.close()
    os.environ["CONTEXTCAP_OCR_DB"] = str(db)
    spec = importlib.util.spec_from_file_location("contextcap_mcp", REPO / "scripts/contextcap-mcp.py")
    mod = importlib.util.module_from_spec(spec)
    sys.modules["contextcap_mcp"] = mod
    spec.loader.exec_module(mod)
    return mod, db


WRITES = st.sampled_from([
    "INSERT INTO lines (key, text) VALUES (1, 'x')",
    "UPDATE frames SET status = 'ok'",
    "DELETE FROM texts",
    "CREATE TABLE t (x)",
    "DROP TABLE line_runs",
    "INSERT INTO lines_fts(lines_fts) VALUES ('integrity-check')",
    "PRAGMA user_version = 3",
    "VACUUM",
])


@settings(max_examples=60, deadline=None)
@given(sql=WRITES)
def test_M1_connect_cannot_write(mcp, sql):
    mod, db = mcp
    before = db.read_bytes()
    con = mod.connect()
    try:
        with pytest.raises(sqlite3.Error):
            con.execute(sql)
            con.commit()
    finally:
        con.close()
    assert db.read_bytes() == before


def test_M2_tools_run_on_empty_db_without_writing(mcp):
    mod, db = mcp
    before = db.read_bytes()
    con = mod.connect()
    try:
        mod.status(con)
        mod.search(con, "TypeError")
        mod.search(con, "ab")
        mod.timeline(con, "2026-10-21")
    finally:
        con.close()
    assert db.read_bytes() == before
