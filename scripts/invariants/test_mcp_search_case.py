"""contextcap-mcp.py の検索が、語の長さによらず ASCII の大文字小文字を区別しないこと（#39、docs/invariants.md の D6）。

    uv run --with pytest --with hypothesis --with "mcp>=2.3,<3" pytest -q scripts/invariants/test_mcp_search_case.py

実 DB は開かない。一時ディレクトリに OCRStore と同じスキーマの DB を作り、行を直接入れる。
3 文字以上は FTS5 trigram、2 文字以下は lines の LIKE の走査で引く。直す前は 2 文字以下（instr）だけ区別していた。
"""

import importlib.util
import json
import re
import sqlite3
import sys
from pathlib import Path

import pytest
from hypothesis import given, settings, strategies as st

REPO = Path(__file__).resolve().parents[2]
SCHEMA = re.search(r'static let schema = """\n(.*?)\n    """', (REPO / "macos/Sources/ContextCap/OCRStore.swift").read_text(), re.S).group(1)

# 大文字小文字だけ違う行を含める。ASCII だけにする（SQLite の LIKE と Python の lower() が同じく畳む範囲）
# LIKE で走査するので、% と _ と \ が文字どおりに引けることも見る
VOCAB = ["ABC", "abc", "Abc", "TypeError: x", "typeerror", "OK", "ok go", "Go", "xY", "会議 AB", "メニュー",
         "100%", "a_b", "x\\y"]


@pytest.fixture(scope="module")
def mod():
    spec = importlib.util.spec_from_file_location("contextcap_mcp_case", REPO / "scripts/contextcap-mcp.py")
    m = importlib.util.module_from_spec(spec)
    sys.modules["contextcap_mcp_case"] = m
    spec.loader.exec_module(m)
    return m


@pytest.fixture(scope="module")
def con(tmp_path_factory):
    """VOCAB の行を 1 行ずつ本文にして、1 枚ずつ 10 分おきの frames にする"""
    db = tmp_path_factory.mktemp("mcp-case") / "ocr.sqlite"
    c = sqlite3.connect(db)
    c.executescript(SCHEMA)
    for i, text in enumerate(VOCAB, start=1):
        c.execute("INSERT INTO lines (id, key, text) VALUES (?, ?, ?)", (i, i, text))
        c.execute("INSERT INTO texts (id, key, line_ids) VALUES (?, ?, ?)", (i, i, json.dumps([i])))
        c.execute("INSERT INTO line_runs (line_id, first_text, last_text) VALUES (?, ?, ?)", (i, i, i))
        c.execute(
            "INSERT INTO frames (day, base, gen, ts, path, text_id, lines, status) VALUES (?, ?, 0, ?, ?, ?, 1, 'ok')",
            ("2026-10-22", f"{i:06d}_000", 1_800_000_000 + i * 600, f"/x/{i}.jpg", i),
        )
    c.commit()
    yield c
    c.close()


def hit_lines(mod, con, term: str) -> set[int]:
    return {lid for lines in mod.term_hits(con, term, 0, 1e12).values() for lid in lines}


def want_lines(term: str) -> set[int]:
    return {i for i, text in enumerate(VOCAB, start=1) if term.lower() in text.lower()}


@pytest.mark.parametrize("term", ["ab", "AB", "aB", "o", "K", "gO", "xy", "abc", "ABC", "aBc", "TYPEERROR",
                                  "%", "_", "a_", "\\", "0%"])
def test_D6_term_hits_fold_ascii_case_at_any_length(mod, con, term):
    assert hit_lines(mod, con, term) == want_lines(term)


# 行から切り出した 1〜4 文字の語の、大文字小文字を入れ替えた形
TERMS = st.sampled_from(VOCAB).flatmap(
    lambda text: st.tuples(st.integers(0, len(text) - 1), st.integers(1, 4)).map(lambda p: text[p[0]:p[0] + p[1]])
).filter(lambda s: s.strip() and '"' not in s).flatmap(
    lambda s: st.lists(st.booleans(), min_size=len(s), max_size=len(s)).map(
        lambda flips: "".join(ch.swapcase() if f else ch for ch, f in zip(s, flips))
    )
)


@settings(max_examples=200, deadline=None)
@given(term=TERMS)
def test_D6_term_hits_match_naive_case_insensitive_substring(mod, con, term):
    assert hit_lines(mod, con, term) == want_lines(term)
    # search（MCP の道具）も語の大文字小文字で結果が変わらない
    a = mod.search(con, term)["windows"]
    b = mod.search(con, term.swapcase())["windows"]
    assert a == b
