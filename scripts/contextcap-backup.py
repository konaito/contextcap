#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = []
# ///
"""ContextCap の文字の DB（ocr.sqlite）を Google Drive に毎日送る（issue #51）。

  contextcap-backup.py run                  1 世代を作って送り、古い世代を消す（LaunchAgent が呼ぶ）
  contextcap-backup.py verify [--id ID]     世代を読み戻し、integrity_check と frames の件数を見る
  contextcap-backup.py restore --out PATH [--id ID]
  contextcap-backup.py rotate               古い世代を消すだけ
  contextcap-backup.py status
  contextcap-backup.py install [--hour H --minute M]
  contextcap-backup.py uninstall

設定は ~/.config/contextcap/backup.env。例は scripts/contextcap-backup.env.example。
手順と止め方、戻し方はルートの README.md の「文字の DB を Google Drive にバックアップする」。
"""

from __future__ import annotations

import argparse
import contextlib
import datetime as dt
import fcntl
import hashlib
import json
import logging
import logging.handlers
import os
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable, Iterator
from dataclasses import dataclass
from pathlib import Path

HOME = Path.home()
DEFAULT_CONFIG = HOME / ".config/contextcap/backup.env"
DEFAULT_LABEL = "app.imichat.contextcap.backup"
# launchd から ~/Documents の下は TCC で読めないので、LaunchAgent はリポジトリの外へ写した本体を動かす。
INSTALL_DIR = HOME / ".local/share/contextcap-backup"
LOG_DIR = HOME / "Library/Logs/contextcap-backup"
LAUNCH_AGENTS = HOME / "Library/LaunchAgents"
MAX_FAILURE_DAYS = 3
LOG_BYTES = 1_000_000
LOG_BACKUPS = 3
PLIST_PATH_ENV = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"

GOG_TRANSIENT_CODES = {7, 8}
GOG_PERMANENT_CODES = {2, 3, 4, 5, 6, 10, 11}
GOG_NOT_FOUND = 5
# スリープ復帰の直後は、ネットワークが戻る前に起動されることがある。名前解決の失敗も一時的とみなす。
GOG_TRANSIENT_STDERR = re.compile(
    r"dial tcp|no such host|connection (?:refused|reset)|network is unreachable|i/o timeout"
    r"|TLS handshake timeout|context deadline exceeded|unexpected EOF|\b50[0234]\b"
    r"|backendError|internalError|rateLimitExceeded|userRateLimitExceeded",
    re.IGNORECASE,
)

log = logging.getLogger("contextcap-backup")


class BackupError(Exception):
    def __init__(self, message: str, *, transient: bool = False, gog_code: int | None = None):
        super().__init__(message)
        self.transient = transient
        self.gog_code = gog_code


@dataclass
class Config:
    path: Path
    account: str = ""
    folder_id: str = ""
    source_db: Path = HOME / "ContextCap-analysis/ocr.sqlite"
    state_dir: Path = HOME / ".local/state/contextcap-backup"
    keep: int = 7
    zstd_level: int = 3
    name_prefix: str = "ocr"
    label: str = DEFAULT_LABEL
    retry_delays: tuple[float, ...] = (30, 120, 480)
    discord_sender: Path | None = HOME / ".agents/skills/discord-webhook/scripts/send_discord.py"
    discord_target: str = "claude"
    gog: str = "/opt/homebrew/bin/gog"
    zstd: str = "/opt/homebrew/bin/zstd"
    sqlite3: str = "/usr/bin/sqlite3"
    upload_timeout: int = 7200

    @property
    def state_file(self) -> Path:
        return self.state_dir / "state.json"

    @property
    def log_file(self) -> Path:
        return LOG_DIR / f"{self.label}.log"

    @property
    def launchd_log(self) -> Path:
        return LOG_DIR / f"{self.label}.launchd.log"

    @property
    def plist_path(self) -> Path:
        return LAUNCH_AGENTS / f"{self.label}.plist"

    def name_pattern(self) -> re.Pattern[str]:
        return re.compile(rf"^{re.escape(self.name_prefix)}-\d{{8}}-\d{{6}}\.sqlite\.zst$")

    def require_drive(self) -> None:
        missing = [k for k, v in (("GOG_ACCOUNT", self.account), ("DRIVE_FOLDER_ID", self.folder_id)) if not v]
        if missing:
            raise BackupError(f"設定 {self.path} に {', '.join(missing)} が無い")


def parse_env_file(text: str) -> dict[str, str]:
    values: dict[str, str] = {}
    for raw in text.splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        if line.startswith("export "):
            line = line[len("export ") :]
        key, sep, value = line.partition("=")
        if not sep:
            raise BackupError(f"設定の行が KEY=VALUE になっていない: {raw!r}")
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
            value = value[1:-1]
        values[key.strip()] = value
    return values


def load_config(path: Path) -> Config:
    cfg = Config(path=path)
    if not path.is_file():
        return cfg
    values = parse_env_file(path.read_text())
    expand = lambda v: Path(os.path.expanduser(v))  # noqa: E731
    try:
        cfg.account = values.get("GOG_ACCOUNT", cfg.account)
        cfg.folder_id = values.get("DRIVE_FOLDER_ID", cfg.folder_id)
        if "SOURCE_DB" in values:
            cfg.source_db = expand(values["SOURCE_DB"])
        if "STATE_DIR" in values:
            cfg.state_dir = expand(values["STATE_DIR"])
        cfg.keep = int(values.get("KEEP", cfg.keep))
        cfg.zstd_level = int(values.get("ZSTD_LEVEL", cfg.zstd_level))
        cfg.name_prefix = values.get("NAME_PREFIX", cfg.name_prefix)
        cfg.label = values.get("LAUNCHD_LABEL", cfg.label)
        if "RETRY_DELAYS" in values:
            cfg.retry_delays = tuple(float(x) for x in values["RETRY_DELAYS"].split(",") if x.strip())
        if "DISCORD_SENDER" in values:
            cfg.discord_sender = expand(values["DISCORD_SENDER"]) if values["DISCORD_SENDER"] else None
        cfg.discord_target = values.get("DISCORD_TARGET", cfg.discord_target)
        cfg.gog = values.get("GOG_BIN", cfg.gog)
        cfg.zstd = values.get("ZSTD_BIN", cfg.zstd)
        cfg.sqlite3 = values.get("SQLITE3_BIN", cfg.sqlite3)
        cfg.upload_timeout = int(values.get("UPLOAD_TIMEOUT", cfg.upload_timeout))
    except ValueError as e:
        raise BackupError(f"設定 {path} の値が読めない: {e}") from e
    if cfg.keep < 1:
        raise BackupError(f"設定 {path} の KEEP は 1 以上にする")
    return cfg


def now_local() -> dt.datetime:
    override = os.environ.get("CONTEXTCAP_BACKUP_NOW")
    if override:
        return dt.datetime.fromisoformat(override).astimezone()
    return dt.datetime.now().astimezone()


def default_state() -> dict:
    return {
        "version": 1,
        "generations": [],
        "consecutive_failure_days": 0,
        "last_failure_date": None,
        "failures_total": 0,
        "last_error": None,
        "last_error_at": None,
        "last_error_transient": None,
        "last_success_at": None,
        "last_run": None,
        "disabled": False,
        "disabled_reason": None,
        "last_notified_date": None,
    }


def load_state(path: Path) -> dict:
    state = default_state()
    if path.exists():
        try:
            state.update(json.loads(path.read_text()))
        except json.JSONDecodeError:
            broken = path.with_name(f"{path.name}.broken-{int(time.time())}")
            path.rename(broken)
            log.warning("状態ファイルが読めないので %s に退けて作り直した", broken)
    return state


def save_state(path: Path, state: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(state, ensure_ascii=False, indent=1) + "\n")
    os.replace(tmp, path)


def run_cmd(cmd: list[str], *, timeout: float, what: str) -> subprocess.CompletedProcess[str]:
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout)
    except subprocess.TimeoutExpired as e:
        raise BackupError(f"{what} が {int(timeout)} 秒で終わらなかった", transient=True) from e


def first_lines(text: str, n: int = 3) -> str:
    return " / ".join(line for line in text.strip().splitlines()[:n])


def classify_gog(code: int, stderr: str) -> bool:
    if code in GOG_TRANSIENT_CODES:
        return True
    if code in GOG_PERMANENT_CODES:
        return False
    return bool(GOG_TRANSIENT_STDERR.search(stderr))


def with_retry(what: str, fn: Callable[[], object], delays: tuple[float, ...], sleep: Callable[[float], None] = time.sleep):
    for attempt in range(len(delays) + 1):
        try:
            return fn()
        except BackupError as e:
            if not e.transient or attempt == len(delays):
                raise
            log.warning("%s: 一時的な失敗（%d 回目）: %s。%g 秒後に再試行", what, attempt + 1, e, delays[attempt])
            sleep(delays[attempt])
    raise AssertionError("unreachable")


class Drive:
    def __init__(self, cfg: Config):
        self.cfg = cfg

    def gog(self, *args: str, timeout: float = 120) -> str:
        cmd = [self.cfg.gog, "--no-input", "-a", self.cfg.account, *args]
        p = run_cmd(cmd, timeout=timeout, what=f"gog {' '.join(args[:2])}")
        if p.returncode != 0:
            raise BackupError(
                f"gog {' '.join(args[:2])}: exit {p.returncode}: {first_lines(p.stderr)}",
                transient=classify_gog(p.returncode, p.stderr),
                gog_code=p.returncode,
            )
        return p.stdout

    def about(self) -> dict:
        out = self.gog("api", "call", "drive", "v3", "about.get", "--params", json.dumps({"fields": "storageQuota,user(emailAddress)"}))
        return json.loads(out)

    def meta(self, file_id: str, fields: str = "id,name,size,md5Checksum,parents,trashed,ownedByMe,mimeType") -> dict | None:
        try:
            return json.loads(self.gog("drive", "raw", file_id, "--fields", fields))
        except BackupError as e:
            if e.gog_code == GOG_NOT_FOUND:
                return None
            raise

    def permissions(self, file_id: str) -> list[dict]:
        return json.loads(self.gog("drive", "permissions", file_id, "--json")).get("permissions", [])

    def list_folder(self, query: str = "trashed = false", max_results: int = 1000) -> list[dict]:
        out = self.gog("drive", "ls", "--parent", self.cfg.folder_id, "--query", query, "--max", str(max_results), "--json")
        return json.loads(out).get("files", [])

    def upload(self, path: Path, name: str) -> dict:
        out = self.gog("drive", "upload", str(path), "--parent", self.cfg.folder_id, "--name", name, "--json", timeout=self.cfg.upload_timeout)
        return json.loads(out)["file"]

    def trash(self, file_id: str) -> None:
        self.gog("drive", "delete", file_id, "--force", "--json")

    def download(self, file_id: str, out: Path) -> None:
        self.gog("drive", "download", file_id, "--out", str(out), "--overwrite", timeout=self.cfg.upload_timeout)


def sql_quote(s: str) -> str:
    return "'" + s.replace("'", "''") + "'"


def sqlite_ro(cfg: Config, db: Path, sql: str, *, timeout: float = 1800) -> str:
    cmd = [cfg.sqlite3, "-readonly", "-bail", "-cmd", ".timeout 60000", str(db), sql]
    p = run_cmd(cmd, timeout=timeout, what="sqlite3")
    if p.returncode != 0:
        raise BackupError(f"sqlite3 ({db.name}): {first_lines(p.stderr)}", transient="locked" in p.stderr or "busy" in p.stderr)
    return p.stdout.strip()


def count_frames(cfg: Config, db: Path) -> int:
    return int(sqlite_ro(cfg, db, "select count(*) from frames;"))


def file_md5(path: Path) -> str:
    h = hashlib.md5()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(8 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def generation_name(cfg: Config, now: dt.datetime) -> str:
    return f"{cfg.name_prefix}-{now:%Y%m%d-%H%M%S}.sqlite.zst"


def plan_rotation(generations: list[dict], keep: int) -> list[dict]:
    newest_per_day: dict[str, dict] = {}
    for g in sorted(generations, key=lambda g: dt.datetime.fromisoformat(g["created"]), reverse=True):
        newest_per_day.setdefault(g["created"][:10], g)
    kept_ids = {newest_per_day[day]["id"] for day in sorted(newest_per_day, reverse=True)[:keep]}
    return [g for g in generations if g["id"] not in kept_ids]


def rotate(cfg: Config, drive: Drive, state: dict, save: Callable[[], None]) -> list[str]:
    pattern = cfg.name_pattern()
    deleted: list[str] = []
    for g in plan_rotation(state["generations"], cfg.keep):
        m = with_retry(f"meta {g['name']}", lambda: drive.meta(g["id"]), cfg.retry_delays)
        if m is None or m.get("trashed"):
            log.info("台帳の %s は Drive に無い（消し済み）。台帳から外す", g["name"])
        elif (
            cfg.folder_id not in m.get("parents", [])
            or m.get("name") != g["name"]
            or not pattern.match(m.get("name", ""))
            or m.get("md5Checksum") != g["md5"]
        ):
            log.warning("台帳の %s（%s）は Drive 側の場所・名前・md5 が台帳と違うので消さない。台帳から外す", g["name"], g["id"])
        else:
            with_retry(f"trash {g['name']}", lambda: drive.trash(g["id"]), cfg.retry_delays)
            log.info("古い世代 %s をゴミ箱に移した", g["name"])
            deleted.append(g["name"])
        state["generations"] = [x for x in state["generations"] if x["id"] != g["id"]]
        save()
    return deleted


def preflight(cfg: Config, drive: Drive, expected_bytes: int) -> int | None:
    about = with_retry("about.get", drive.about, cfg.retry_delays)
    email = about.get("user", {}).get("emailAddress", "")
    if email.lower() != cfg.account.lower():
        raise BackupError(f"gog が {email} で返した。設定のアカウントと違うので送らない")
    quota = about.get("storageQuota", {})
    free = int(quota["limit"]) - int(quota["usage"]) if quota.get("limit") else None
    if free is not None and free < expected_bytes * cfg.keep:
        raise BackupError(f"Drive の空きが {free} バイトで、{cfg.keep} 世代分（約 {expected_bytes * cfg.keep} バイト）に足りない")
    folder = with_retry("meta folder", lambda: drive.meta(cfg.folder_id, "id,mimeType,trashed,ownedByMe"), cfg.retry_delays)
    if folder is None:
        raise BackupError("DRIVE_FOLDER_ID のフォルダが見つからない")
    if folder.get("mimeType") != "application/vnd.google-apps.folder" or folder.get("trashed") or not folder.get("ownedByMe"):
        raise BackupError("DRIVE_FOLDER_ID が、自分の持つゴミ箱に入っていないフォルダではない")
    perms = with_retry("permissions", lambda: drive.permissions(cfg.folder_id), cfg.retry_delays)
    others = [p for p in perms if p.get("role") != "owner"]
    if others:
        raise BackupError(f"送り先のフォルダに owner 以外の権限が {len(others)} 件ある。共有されているので送らない")
    return free


def upload_generation(cfg: Config, drive: Drive, zst: Path, name: str, md5: str, size: int) -> dict:
    def matches(m: dict | None) -> bool:
        return bool(m) and m.get("md5Checksum") == md5 and int(m.get("size", -1)) == size and cfg.folder_id in m.get("parents", [])

    def attempt() -> dict:
        for f in drive.list_folder(f"name = {sql_quote(name)} and trashed = false", max_results=10):
            m = drive.meta(f["id"])
            if matches(m):
                log.info("前の試行で送れていた %s をそのまま使う", name)
                return m  # type: ignore[return-value]
        uploaded = drive.upload(zst, name)
        m = drive.meta(uploaded["id"])
        if not matches(m):
            drive.trash(uploaded["id"])
            raise BackupError("送った後の Drive 側の md5 か大きさが手元と合わない", transient=True)
        return m  # type: ignore[return-value]

    return with_retry(f"upload {name}", attempt, cfg.retry_delays)


@contextlib.contextmanager
def work_dir(cfg: Config, kind: str = "tmp") -> Iterator[Path]:
    root = cfg.state_dir / kind
    root.mkdir(parents=True, exist_ok=True)
    path = Path(tempfile.mkdtemp(prefix="work.", dir=root))
    try:
        yield path
    finally:
        shutil.rmtree(path, ignore_errors=True)


def clear_stale_work(cfg: Config) -> None:
    root = cfg.state_dir / "tmp"
    if root.is_dir():
        for child in root.iterdir():
            log.warning("前の実行が残した一時ファイル %s を消す", child)
            shutil.rmtree(child, ignore_errors=True)


def backup_once(cfg: Config, drive: Drive, state: dict, now: dt.datetime, save: Callable[[], None]) -> dict:
    cfg.require_drive()
    src = cfg.source_db
    if not src.is_file():
        raise BackupError(f"元の DB が無い: {src}")
    wal = src.with_name(src.name + "-wal")
    src_bytes = src.stat().st_size + (wal.stat().st_size if wal.exists() else 0)
    previous = [g["bytes"] for g in state["generations"]]
    expected = previous[-1] if previous else src_bytes
    started = time.monotonic()
    metrics: dict = {"started_at": now.isoformat(timespec="seconds")}

    metrics["drive_free_bytes"] = preflight(cfg, drive, expected)

    with work_dir(cfg) as work:
        free_local = shutil.disk_usage(work).free
        if free_local < src_bytes * 2:
            raise BackupError(f"手元の空きが {free_local} バイトで、写しと圧縮に要る約 {src_bytes * 2} バイトに足りない")

        copy = work / "ocr.sqlite"
        t = time.monotonic()
        metrics["frames_source_before"] = count_frames(cfg, src)
        # cp では書き込み途中の頁を拾う。sqlite3 の .backup は 100 頁ごとに読み直し、
        # 5 秒おきに書かれる DB では最初からやり直し続ける。VACUUM INTO は 1 つの読み取りトランザクションで写す。
        sqlite_ro(cfg, src, f"VACUUM INTO {sql_quote(str(copy))};")
        metrics["frames_source_after"] = count_frames(cfg, src)
        metrics["snapshot_seconds"] = round(time.monotonic() - t, 1)

        t = time.monotonic()
        check = sqlite_ro(cfg, copy, "PRAGMA integrity_check;")
        if check != "ok":
            raise BackupError(f"写しの integrity_check が ok でない: {first_lines(check)}")
        metrics["integrity_seconds"] = round(time.monotonic() - t, 1)
        metrics["frames"] = count_frames(cfg, copy)
        latest = sqlite_ro(cfg, copy, "select max(ts) from frames;")
        metrics["latest_frame_at"] = dt.datetime.fromtimestamp(float(latest)).astimezone().isoformat(timespec="seconds") if latest else None
        metrics["raw_bytes"] = copy.stat().st_size

        name = generation_name(cfg, now)
        zst = work / name
        t = time.monotonic()
        for cmd, what in (
            ([cfg.zstd, "-q", "-f", "-T0", f"-{cfg.zstd_level}", str(copy), "-o", str(zst)], "zstd"),
            ([cfg.zstd, "-q", "-t", str(zst)], "zstd -t"),
        ):
            p = run_cmd(cmd, timeout=1800, what=what)
            if p.returncode != 0:
                raise BackupError(f"{what}: {first_lines(p.stderr)}")
        copy.unlink()
        metrics["compress_seconds"] = round(time.monotonic() - t, 1)
        size = zst.stat().st_size
        md5 = file_md5(zst)
        metrics["bytes"] = size
        free = metrics["drive_free_bytes"]
        if free is not None and free < size * cfg.keep:
            raise BackupError(f"Drive の空きが {free} バイトで、{cfg.keep} 世代分（{size * cfg.keep} バイト）に足りない")

        t = time.monotonic()
        m = upload_generation(cfg, drive, zst, name, md5, size)
        metrics["upload_seconds"] = round(time.monotonic() - t, 1)

    gen = {
        "id": m["id"],
        "name": name,
        "created": now.isoformat(timespec="seconds"),
        "bytes": size,
        "raw_bytes": metrics["raw_bytes"],
        "md5": md5,
        "frames": metrics["frames"],
        "latest_frame_at": metrics["latest_frame_at"],
    }
    state["generations"].append(gen)
    save()
    metrics["name"] = name
    metrics["file_id"] = m["id"]
    metrics["deleted"] = rotate(cfg, drive, state, save)
    metrics["generations"] = len(state["generations"])
    metrics["total_seconds"] = round(time.monotonic() - started, 1)
    return metrics


def notify_discord(cfg: Config, title: str, description: str, color: str) -> None:
    sender = cfg.discord_sender
    if not sender or not sender.is_file():
        log.warning("Discord の送り口 %s が無いので知らせていない", sender)
        return
    cmd = [sys.executable, str(sender), "--target", cfg.discord_target, "--title", title, "--description", description[:1800], "--color", color, "--footer", cfg.label]
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        log.error("Discord への送信が 60 秒で終わらなかった")
        return
    log.info("Discord: exit %d %s %s", p.returncode, first_lines(p.stdout), first_lines(p.stderr))


def disable_launch_agent(cfg: Config) -> None:
    target = f"gui/{os.getuid()}/{cfg.label}"
    p = subprocess.run(["/bin/launchctl", "disable", target], capture_output=True, text=True)
    log.warning("launchctl disable %s: exit %d %s", target, p.returncode, first_lines(p.stderr))
    if os.environ.get("XPC_SERVICE_NAME") == cfg.label:
        log.warning("launchctl bootout %s（このプロセスも止まる）", target)
        logging.shutdown()
        # bootout はこのプロセス自身を止めるので、状態の保存と通知を済ませた最後に呼ぶ。
        subprocess.run(["/bin/launchctl", "bootout", target], capture_output=True, text=True)


def handle_failure(
    cfg: Config,
    state: dict,
    err: BackupError,
    now: dt.datetime,
    save: Callable[[], None],
    notify: Callable[[Config, str, str, str], None] | None = None,
    disable: Callable[[Config], None] | None = None,
) -> None:
    notify = notify or notify_discord
    disable = disable or disable_launch_agent
    today = now.date().isoformat()
    state["failures_total"] += 1
    state["last_error"] = str(err)[:1000]
    state["last_error_at"] = now.isoformat(timespec="seconds")
    state["last_error_transient"] = err.transient
    if state["last_failure_date"] != today:
        state["consecutive_failure_days"] += 1
        state["last_failure_date"] = today
    save()
    log.error("失敗（%s、%d 日続けて）: %s", "一時的" if err.transient else "直らない", state["consecutive_failure_days"], err)
    if state["consecutive_failure_days"] >= MAX_FAILURE_DAYS:
        state["disabled"] = True
        state["disabled_reason"] = f"{state['consecutive_failure_days']} 日続けて失敗した。最後のエラー: {err}"[:1000]
        state["last_notified_date"] = today
        save()
        notify(
            cfg,
            "ContextCap のバックアップを止めた",
            f"{state['consecutive_failure_days']} 日続けて失敗したので LaunchAgent を無効にした。\n最後のエラー: {err}\n"
            f"直したら `contextcap-backup.py install` で入れ直す。状態: {cfg.state_file}",
            "error",
        )
        disable(cfg)
    elif not err.transient and state.get("last_notified_date") != today:
        state["last_notified_date"] = today
        save()
        notify(
            cfg,
            "ContextCap のバックアップが失敗した（直らないエラー）",
            f"再試行せずに止めた。直すまで毎日失敗し、{MAX_FAILURE_DAYS} 日続くと LaunchAgent を無効にする。\nエラー: {err}",
            "warning",
        )


def handle_success(state: dict, metrics: dict, now: dt.datetime, save: Callable[[], None]) -> None:
    state["consecutive_failure_days"] = 0
    state["last_failure_date"] = None
    state["last_success_at"] = now.isoformat(timespec="seconds")
    state["last_run"] = metrics
    save()
    log.info("成功: %s", json.dumps(metrics, ensure_ascii=False))


def setup_logging(cfg: Config) -> None:
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    with contextlib.suppress(FileNotFoundError):
        if cfg.launchd_log.stat().st_size > LOG_BYTES:
            cfg.launchd_log.write_text("")
    handler = logging.handlers.RotatingFileHandler(cfg.log_file, maxBytes=LOG_BYTES, backupCount=LOG_BACKUPS, encoding="utf-8")
    fmt = logging.Formatter("%(asctime)s %(levelname)s [%(process)d] %(message)s")
    handler.setFormatter(fmt)
    log.addHandler(handler)
    if os.environ.get("XPC_SERVICE_NAME") != cfg.label:
        stream = logging.StreamHandler()
        stream.setFormatter(fmt)
        log.addHandler(stream)
    log.setLevel(logging.INFO)


@contextlib.contextmanager
def state_lock(cfg: Config) -> Iterator[bool]:
    cfg.state_dir.mkdir(parents=True, exist_ok=True)
    with (cfg.state_dir / "lock").open("w") as f:
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            yield False
            return
        yield True


def raise_on_sigterm() -> None:
    def handler(signum, frame):
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, handler)


def cmd_run(cfg: Config, args: argparse.Namespace, config_error: BackupError | None = None) -> int:
    with state_lock(cfg) as locked:
        if not locked:
            log.info("別の実行が動いているので何もしない")
            return 0
        state = load_state(cfg.state_file)
        if state["disabled"]:
            log.warning("無効になっている（%s）。install で入れ直すまで何もしない", state["disabled_reason"])
            return 0
        clear_stale_work(cfg)
        now = now_local()
        save = lambda: save_state(cfg.state_file, state)  # noqa: E731
        log.info("開始: %s → Drive フォルダ（%s）", cfg.source_db, cfg.label)
        try:
            if config_error is not None:
                raise config_error
            metrics = backup_once(cfg, Drive(cfg), state, now, save)
        except BackupError as e:
            handle_failure(cfg, state, e, now, save)
            return 1
        except Exception as e:  # noqa: BLE001
            log.exception("想定外の例外")
            handle_failure(cfg, state, BackupError(f"想定外の例外: {e!r}"), now, save)
            return 1
        handle_success(state, metrics, now, save)
        return 0


def cmd_rotate(cfg: Config, args: argparse.Namespace) -> int:
    cfg.require_drive()
    with state_lock(cfg) as locked:
        if not locked:
            print("別の実行が動いている", file=sys.stderr)
            return 1
        state = load_state(cfg.state_file)
        deleted = rotate(cfg, Drive(cfg), state, lambda: save_state(cfg.state_file, state))
        print(json.dumps({"deleted": deleted, "kept": [g["name"] for g in state["generations"]]}, ensure_ascii=False, indent=1))
        return 0


def pick_generation(cfg: Config, drive: Drive, file_id: str | None) -> dict:
    state = load_state(cfg.state_file)
    if file_id:
        known = next((g for g in state["generations"] if g["id"] == file_id), None)
        if known:
            return known
        m = drive.meta(file_id)
        if m is None:
            raise BackupError(f"{file_id} が Drive に無い")
        return {"id": file_id, "name": m["name"], "md5": m.get("md5Checksum"), "frames": None}
    if state["generations"]:
        return max(state["generations"], key=lambda g: dt.datetime.fromisoformat(g["created"]))
    pattern = cfg.name_pattern()
    files = [f for f in drive.list_folder() if pattern.match(f.get("name", ""))]
    if not files:
        raise BackupError("台帳にも Drive のフォルダにも世代が無い")
    newest = max(files, key=lambda f: f["name"])
    m = drive.meta(newest["id"]) or {}
    return {"id": newest["id"], "name": newest["name"], "md5": m.get("md5Checksum"), "frames": None}


def cmd_restore(cfg: Config, args: argparse.Namespace) -> int:
    cfg.require_drive()
    out: Path | None = Path(os.path.expanduser(args.out)).resolve() if getattr(args, "out", None) else None
    if out is not None:
        if out.exists():
            raise BackupError(f"{out} はもうある。上書きしない")
        if out == cfg.source_db.resolve():
            raise BackupError("元の DB の場所には書き戻さない。別の場所に出してから入れ替える")
    drive = Drive(cfg)
    gen = pick_generation(cfg, drive, args.id)
    started = time.monotonic()
    with work_dir(cfg, "restore-tmp") as work:
        zst = work / gen["name"]
        with_retry("download", lambda: drive.download(gen["id"], zst), cfg.retry_delays)
        downloaded_md5 = file_md5(zst)
        db = work / "ocr.sqlite"
        p = run_cmd([cfg.zstd, "-q", "-d", str(zst), "-o", str(db)], timeout=1800, what="zstd -d")
        if p.returncode != 0:
            raise BackupError(f"zstd -d: {first_lines(p.stderr)}")
        check = sqlite_ro(cfg, db, "PRAGMA integrity_check;")
        frames = count_frames(cfg, db)
        result = {
            "id": gen["id"],
            "name": gen["name"],
            "zst_bytes": zst.stat().st_size,
            "raw_bytes": db.stat().st_size,
            "md5_matches_ledger": None if not gen.get("md5") else downloaded_md5 == gen["md5"],
            "integrity_check": check,
            "frames": frames,
            "frames_in_ledger": gen.get("frames"),
            "frames_match": None if gen.get("frames") is None else frames == gen["frames"],
            "seconds": round(time.monotonic() - started, 1),
        }
        if out is not None:
            out.parent.mkdir(parents=True, exist_ok=True)
            shutil.move(str(db), out)
            result["restored_to"] = str(out)
    print(json.dumps(result, ensure_ascii=False, indent=1))
    ok = check == "ok" and result["frames_match"] is not False and result["md5_matches_ledger"] is not False
    return 0 if ok else 1


def cmd_status(cfg: Config, args: argparse.Namespace) -> int:
    state = load_state(cfg.state_file)
    p = subprocess.run(["/bin/launchctl", "print", f"gui/{os.getuid()}/{cfg.label}"], capture_output=True, text=True)
    loaded = p.returncode == 0
    summary = {
        "config": str(cfg.path),
        "config_exists": cfg.path.is_file(),
        "label": cfg.label,
        "plist": str(cfg.plist_path),
        "plist_exists": cfg.plist_path.is_file(),
        "loaded": loaded,
        "log": str(cfg.log_file),
        "state": str(cfg.state_file),
        **{k: state[k] for k in ("disabled", "disabled_reason", "consecutive_failure_days", "failures_total", "last_error", "last_error_at", "last_success_at")},
        "generations": [{k: g.get(k) for k in ("name", "created", "bytes", "frames")} for g in state["generations"]],
        "last_run": state["last_run"],
    }
    print(json.dumps(summary, ensure_ascii=False, indent=1))
    return 0


def build_plist(cfg: Config, script: Path, uv: str, hour: int, minute: int) -> dict:
    return {
        "Label": cfg.label,
        # 途中でスリープに入ると送信が切れるので、実行中だけアイドルスリープを止める。
        "ProgramArguments": ["/usr/bin/caffeinate", "-i", uv, "run", "--offline", "--script", str(script), "--config", str(cfg.path), "run"],
        "StartCalendarInterval": {"Hour": hour, "Minute": minute},
        "ProcessType": "Background",
        "LowPriorityIO": True,
        "Nice": 10,
        "EnvironmentVariables": {"PATH": PLIST_PATH_ENV},
        "StandardOutPath": str(cfg.launchd_log),
        "StandardErrorPath": str(cfg.launchd_log),
    }


def cmd_install(cfg: Config, args: argparse.Namespace) -> int:
    cfg.require_drive()
    uv = shutil.which("uv") or "/opt/homebrew/bin/uv"
    if not Path(uv).is_file():
        raise BackupError("uv が見つからない")
    INSTALL_DIR.mkdir(parents=True, exist_ok=True)
    script = INSTALL_DIR / "contextcap-backup.py"
    source = Path(__file__).resolve()
    if source != script.resolve():
        shutil.copy2(source, script)
    script.chmod(0o755)
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    LAUNCH_AGENTS.mkdir(parents=True, exist_ok=True)
    cfg.plist_path.write_bytes(plistlib.dumps(build_plist(cfg, script, uv, args.hour, args.minute)))
    lint = subprocess.run(["/usr/bin/plutil", "-lint", str(cfg.plist_path)], capture_output=True, text=True)
    if lint.returncode != 0:
        raise BackupError(f"plist が壊れている: {lint.stdout.strip()}")
    with state_lock(cfg) as locked:
        if not locked:
            raise BackupError("実行中なので入れ直せない。終わってからもう一度")
        state = load_state(cfg.state_file)
        state.update(disabled=False, disabled_reason=None, consecutive_failure_days=0, last_failure_date=None)
        save_state(cfg.state_file, state)
    domain = f"gui/{os.getuid()}"
    subprocess.run(["/bin/launchctl", "bootout", f"{domain}/{cfg.label}"], capture_output=True, text=True)
    subprocess.run(["/bin/launchctl", "enable", f"{domain}/{cfg.label}"], check=True)
    boot = subprocess.run(["/bin/launchctl", "bootstrap", domain, str(cfg.plist_path)], capture_output=True, text=True)
    if boot.returncode != 0:
        raise BackupError(f"launchctl bootstrap: exit {boot.returncode}: {first_lines(boot.stderr)}")
    print(f"入れた: {cfg.plist_path}（毎日 {args.hour:02d}:{args.minute:02d}、寝ていた分は起きたときに走る）")
    print(f"本体: {script}")
    print(f"今すぐ 1 回: launchctl kickstart -k {domain}/{cfg.label}")
    print(f"ログ: {cfg.log_file}")
    return 0


def cmd_uninstall(cfg: Config, args: argparse.Namespace) -> int:
    target = f"gui/{os.getuid()}/{cfg.label}"
    p = subprocess.run(["/bin/launchctl", "bootout", target], capture_output=True, text=True)
    print(f"launchctl bootout {target}: exit {p.returncode}")
    if cfg.plist_path.exists():
        cfg.plist_path.unlink()
        print(f"消した: {cfg.plist_path}")
    print(f"残したもの: {INSTALL_DIR}、{cfg.path}、{cfg.state_dir}、{LOG_DIR}、Drive の世代")
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--config", default=str(DEFAULT_CONFIG))
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("run")
    sub.add_parser("rotate")
    sub.add_parser("status")
    p_verify = sub.add_parser("verify")
    p_verify.add_argument("--id")
    p_restore = sub.add_parser("restore")
    p_restore.add_argument("--out", required=True)
    p_restore.add_argument("--id")
    p_install = sub.add_parser("install")
    p_install.add_argument("--hour", type=int, default=10)
    p_install.add_argument("--minute", type=int, default=30)
    sub.add_parser("uninstall")
    args = parser.parse_args(argv)

    raise_on_sigterm()
    config_path = Path(os.path.expanduser(args.config))
    try:
        cfg = load_config(config_path)
    except BackupError as e:
        if args.command != "run":
            print(f"設定が読めない: {e}", file=sys.stderr)
            return 2
        cfg = Config(path=config_path)
        setup_logging(cfg)
        return cmd_run(cfg, args, config_error=e)
    setup_logging(cfg)
    commands = {
        "run": cmd_run,
        "rotate": cmd_rotate,
        "status": cmd_status,
        "verify": cmd_restore,
        "restore": cmd_restore,
        "install": cmd_install,
        "uninstall": cmd_uninstall,
    }
    try:
        return commands[args.command](cfg, args)
    except BackupError as e:
        log.error("%s: %s", args.command, e)
        print(f"{args.command}: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
