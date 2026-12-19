import datetime as dt
import importlib.util
import sys
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "contextcap-backup.py"
spec = importlib.util.spec_from_file_location("contextcap_backup", SCRIPT)
cb = importlib.util.module_from_spec(spec)
sys.modules["contextcap_backup"] = cb
spec.loader.exec_module(cb)

FOLDER = "folder-1"


@pytest.fixture(autouse=True)
def no_real_side_effects(monkeypatch):
    sent: list[tuple] = []
    monkeypatch.setattr(cb, "notify_discord", lambda *a: sent.append(a))
    monkeypatch.setattr(cb, "disable_launch_agent", lambda *a: sent.append(("disable", *a)))
    return sent
JST = dt.timezone(dt.timedelta(hours=9))


def gen(day: int, hour: int = 10, minute: int = 30) -> dict:
    created = dt.datetime(2026, 12, day, hour, minute, tzinfo=JST)
    name = f"ocr-{created:%Y%m%d-%H%M%S}.sqlite.zst"
    return {"id": f"id-{day}-{hour}{minute:02d}", "name": name, "created": created.isoformat(), "md5": f"md5-{name}", "bytes": 10}


def config(tmp_path: Path, **kw) -> "cb.Config":
    cfg = cb.Config(path=tmp_path / "backup.env", account="me@example.com", folder_id=FOLDER, state_dir=tmp_path / "state")
    cfg.retry_delays = (0, 0, 0)
    for k, v in kw.items():
        setattr(cfg, k, v)
    return cfg


class FakeDrive:
    def __init__(self, files: list[dict]):
        self.files = {f["id"]: dict(f) for f in files}
        self.trashed: list[str] = []
        self.uploads: list[str] = []

    def meta(self, file_id, fields=None):
        f = self.files.get(file_id)
        return None if f is None else dict(f)

    def trash(self, file_id):
        self.trashed.append(file_id)
        self.files[file_id]["trashed"] = True

    def list_folder(self, query="trashed = false", max_results=1000):
        return [f for f in self.files.values() if not f.get("trashed") and f"'{f['name']}'" in query]

    def upload(self, path, name):
        fid = f"up-{len(self.uploads)}"
        self.uploads.append(fid)
        self.files[fid] = {"id": fid, "name": name, "parents": [FOLDER], "md5Checksum": cb.file_md5(path), "size": str(path.stat().st_size)}
        return {"id": fid}


def drive_file(g: dict, **kw) -> dict:
    return {"id": g["id"], "name": g["name"], "parents": [FOLDER], "md5Checksum": g["md5"], "trashed": False, **kw}


def test_plan_rotation_drops_only_the_oldest_day_when_eight_days_exist():
    gens = [gen(d) for d in range(10, 18)]
    assert [g["id"] for g in cb.plan_rotation(gens, 7)] == ["id-10-1030"]


def test_plan_rotation_keeps_only_the_newest_generation_of_a_day():
    gens = [gen(15, 9), gen(15, 21), gen(16)]
    assert [g["id"] for g in cb.plan_rotation(gens, 7)] == ["id-15-930"]


def test_plan_rotation_deletes_nothing_under_the_limit():
    assert cb.plan_rotation([gen(d) for d in range(10, 17)], 7) == []


def test_rotate_trashes_only_ledger_files_and_never_the_decoys(tmp_path):
    cfg = config(tmp_path)
    gens = [gen(d) for d in range(10, 18)]
    decoy = {"id": "decoy", "name": "ocr-20261201-000000.sqlite.zst", "parents": [FOLDER], "md5Checksum": "x", "trashed": False}
    unrelated = {"id": "notes", "name": "notes.txt", "parents": [FOLDER], "md5Checksum": "y", "trashed": False}
    drive = FakeDrive([drive_file(g) for g in gens] + [decoy, unrelated])
    state = {"generations": list(gens)}

    deleted = cb.rotate(cfg, drive, state, lambda: None)

    assert drive.trashed == ["id-10-1030"]
    assert deleted == [gens[0]["name"]]
    assert [g["id"] for g in state["generations"]] == [g["id"] for g in gens[1:]]


@pytest.mark.parametrize(
    "change",
    [{"parents": ["elsewhere"]}, {"md5Checksum": "replaced"}, {"name": "renamed.sqlite.zst"}],
)
def test_rotate_does_not_trash_a_ledger_entry_that_no_longer_matches_drive(tmp_path, change):
    cfg = config(tmp_path)
    gens = [gen(d) for d in range(10, 18)]
    files = [drive_file(g) for g in gens]
    files[0].update(change)
    drive = FakeDrive(files)
    state = {"generations": list(gens)}

    cb.rotate(cfg, drive, state, lambda: None)

    assert drive.trashed == []
    assert len(state["generations"]) == 7


def test_rotate_forgets_ledger_entries_already_gone_from_drive(tmp_path):
    cfg = config(tmp_path)
    gens = [gen(d) for d in range(10, 18)]
    drive = FakeDrive([drive_file(g) for g in gens[1:]])
    state = {"generations": list(gens)}

    cb.rotate(cfg, drive, state, lambda: None)

    assert drive.trashed == []
    assert len(state["generations"]) == 7


@pytest.mark.parametrize(
    ("code", "stderr", "transient"),
    [
        (7, "", True),
        (8, "", True),
        (4, "No auth for drive nobody@example.com.", False),
        (5, "Google API error (404 notFound): File not found: x.", False),
        (6, "Google API error (403 storageQuotaExceeded)", False),
        (2, "missing --account", False),
        (1, 'round trip: proxyconnect tcp: dial tcp 127.0.0.1:9: connect: connection refused', True),
        (1, "round trip: proxyconnect tcp: dial tcp: lookup nonexistent.invalid: no such host", True),
        (1, "Google API error (503 backendError)", True),
        (1, "open /nonexistent: no such file or directory", False),
    ],
)
def test_classify_gog_matches_measured_exit_codes(code, stderr, transient):
    assert cb.classify_gog(code, stderr) is transient


def test_with_retry_gives_up_after_three_retries_with_growing_delays():
    calls, sleeps = [], []

    def fail():
        calls.append(1)
        raise cb.BackupError("timeout", transient=True)

    with pytest.raises(cb.BackupError):
        cb.with_retry("x", fail, (30, 120, 480), sleep=sleeps.append)
    assert len(calls) == 4
    assert sleeps == [30, 120, 480]


def test_with_retry_stops_at_once_on_a_permanent_error():
    calls = []

    def fail():
        calls.append(1)
        raise cb.BackupError("auth", transient=False)

    with pytest.raises(cb.BackupError):
        cb.with_retry("x", fail, (30, 120, 480), sleep=lambda s: None)
    assert len(calls) == 1


def test_failures_count_days_not_runs_and_disable_on_the_third_day(tmp_path):
    cfg = config(tmp_path)
    state = cb.default_state()
    notes, disabled = [], []
    notify = lambda c, title, body, color: notes.append(title)  # noqa: E731
    disable = lambda c: disabled.append(c.label)  # noqa: E731

    def fail(day, transient):
        now = dt.datetime(2026, 12, day, 10, 30, tzinfo=JST)
        cb.handle_failure(cfg, state, cb.BackupError("boom", transient=transient), now, lambda: None, notify, disable)

    fail(19, True)
    fail(19, True)
    assert state["consecutive_failure_days"] == 1
    assert state["failures_total"] == 2
    assert notes == []

    fail(20, False)
    fail(20, False)
    assert state["consecutive_failure_days"] == 2
    assert len(notes) == 1
    assert disabled == []

    fail(21, True)
    assert state["consecutive_failure_days"] == 3
    assert state["disabled"] is True
    assert disabled == [cfg.label]
    assert notes[-1] == "ContextCap のバックアップを止めた"


def test_success_resets_the_failure_streak(tmp_path):
    state = cb.default_state()
    state.update(consecutive_failure_days=2, last_failure_date="2026-12-18")
    cb.handle_success(state, {"name": "x"}, dt.datetime(2026, 12, 19, tzinfo=JST), lambda: None)
    assert state["consecutive_failure_days"] == 0
    assert state["last_failure_date"] is None


def test_upload_trashes_its_own_upload_when_drive_md5_differs(tmp_path):
    cfg = config(tmp_path)
    zst = tmp_path / "a.zst"
    zst.write_bytes(b"data")

    class CorruptingDrive(FakeDrive):
        def upload(self, path, name):
            r = super().upload(path, name)
            self.files[r["id"]]["md5Checksum"] = "corrupted"
            return r

    drive = CorruptingDrive([])
    with pytest.raises(cb.BackupError):
        cb.upload_generation(cfg, drive, zst, "ocr-20261219-103000.sqlite.zst", cb.file_md5(zst), 4)
    assert drive.trashed == drive.uploads
    assert len(drive.uploads) == 4


def test_upload_reuses_a_file_a_previous_attempt_already_sent(tmp_path):
    cfg = config(tmp_path)
    zst = tmp_path / "a.zst"
    zst.write_bytes(b"data")
    name = "ocr-20261219-103000.sqlite.zst"
    existing = {"id": "sent", "name": name, "parents": [FOLDER], "md5Checksum": cb.file_md5(zst), "size": "4"}
    drive = FakeDrive([existing])

    m = cb.upload_generation(cfg, drive, zst, name, cb.file_md5(zst), 4)

    assert m["id"] == "sent"
    assert drive.uploads == []


def test_parse_env_file_reads_quotes_comments_and_export():
    values = cb.parse_env_file("# c\nexport GOG_ACCOUNT='a@b'\nDRIVE_FOLDER_ID=\"f\"\nKEEP=7\n")
    assert values == {"GOG_ACCOUNT": "a@b", "DRIVE_FOLDER_ID": "f", "KEEP": "7"}


def test_missing_drive_settings_is_a_permanent_error(tmp_path):
    cfg = cb.load_config(tmp_path / "none.env")
    with pytest.raises(cb.BackupError) as e:
        cfg.require_drive()
    assert e.value.transient is False


def test_an_unreadable_config_is_counted_as_a_failure_of_the_run(tmp_path, monkeypatch, no_real_side_effects):
    monkeypatch.setattr(cb, "LOG_DIR", tmp_path / "logs")
    bad = tmp_path / "backup.env"
    bad.write_text("this line has no equals sign\n")
    state_dir = tmp_path / "state"
    monkeypatch.setattr(cb.Config, "__init__", _config_init_with_state_dir(state_dir))

    assert cb.main(["--config", str(bad), "run"]) == 1

    state = cb.load_state(state_dir / "state.json")
    assert state["failures_total"] == 1
    assert "KEY=VALUE" in state["last_error"]
    assert state["last_error_transient"] is False
    assert [a[1] for a in no_real_side_effects] == ["ContextCap のバックアップが失敗した（直らないエラー）"]


def _config_init_with_state_dir(state_dir):
    original = cb.Config.__init__

    def init(self, *a, **kw):
        original(self, *a, **kw)
        self.state_dir = state_dir

    return init
