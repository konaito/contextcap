"""scripts/ のハイフン入りスクリプトを試験から読み込むための共通部分。"""

import importlib.util
import sys
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]


def load_script(name: str):
    """scripts/<name>.py をモジュールとして読む（ハイフン入りの名前は import 文で書けない）。"""
    path = REPO / "scripts" / f"{name}.py"
    mod_name = name.replace("-", "_")
    spec = importlib.util.spec_from_file_location(mod_name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.modules[mod_name] = mod
    spec.loader.exec_module(mod)
    return mod
