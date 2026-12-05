"""過去の不具合: LP を GitHub Pages のサブパスに出すと、ルート始まりのパスが外れる（82dce96、PR #31）。

LP は https://konaito.github.io/contextcap/ に出る。PR #16 の lp/site は `/icon.svg` や
`/skills.md` のようにルート始まりで書いてあり、Pages では konaito.github.io/icon.svg を引いて
404 になる。サイト内の旧ドメイン contextcap.fybe.jp の URL も直した。

性質: lp/site のすべての HTML・Markdown・テキストで、href / src の参照はルート始まりでなく、
サイト内の相対参照は実在するファイルを指す。旧ドメインは残っていない。
生成ではなく、いまのサイトの全ファイルを全件で確かめる。
"""

import re
from pathlib import Path
from urllib.parse import urlsplit

SITE = Path(__file__).resolve().parents[2] / "lp" / "site"
REF = re.compile(r"""(?:href|src)\s*=\s*["']([^"']+)["']""")
TEXT_SUFFIXES = {".html", ".md", ".txt", ".svg", ".css", ".js"}


def site_files():
    return [p for p in SITE.rglob("*") if p.is_file() and p.suffix in TEXT_SUFFIXES]


def test_site_has_pages():
    assert any(p.suffix == ".html" for p in site_files())


def test_no_root_relative_references():
    bad = []
    for p in site_files():
        for ref in REF.findall(p.read_text(encoding="utf-8", errors="replace")):
            if ref.startswith("/") and not ref.startswith("//"):
                bad.append(f"{p.relative_to(SITE)}: {ref}")
    assert bad == []


def test_relative_references_resolve():
    missing = []
    for p in site_files():
        for ref in REF.findall(p.read_text(encoding="utf-8", errors="replace")):
            parts = urlsplit(ref)
            if parts.scheme or parts.netloc or ref.startswith("#") or not parts.path:
                continue
            target = (p.parent / parts.path).resolve()
            if target.is_dir():
                target = target / "index.html"
            if not target.exists():
                missing.append(f"{p.relative_to(SITE)}: {ref}")
    assert missing == []


def test_old_domain_is_gone():
    hits = [str(p.relative_to(SITE)) for p in site_files()
            if "contextcap.fybe.jp" in p.read_text(encoding="utf-8", errors="replace")]
    assert hits == []
