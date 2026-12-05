#!/usr/bin/env bash
# 過去の不具合の property test（Python 側）を流す。uv が hypothesis と pytest を一時環境に入れる。
#
#   ./tests/property/run.sh            # 全部
#   ./tests/property/run.sh -k alarm   # 名前で絞る
set -euo pipefail
cd "$(dirname "$0")"
exec uv run --quiet --python 3.12 --with 'hypothesis==6.170.28' --with 'pytest==9.2.0' \
  pytest -q -p no:cacheprovider "$@" .
