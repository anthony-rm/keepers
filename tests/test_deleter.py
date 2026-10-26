"""Task 12a/12b — verifier wrapper + commit-flow tests (no real Photos needed)."""

from __future__ import annotations

import datetime as _dt
import json

import pytest

from keepers.deleter import (
    ABORT_EMPTY_PLAN, ABORT_LIBRARY_MISMATCH, ABORT_NOT_CONFIRMED,
    ABORT_PLAN_INVALID, ABORT_VERIFIER_UNAVAILABLE, BridgeError, Committer,
    CommitOutcome, PhotosBridge,
)
from keepers.helper import Helper, HelperError
from keepers.verifier import (
    LiveState, Verifier, parse_verifier_output, REASON_BUILD_FAILED,
    REASON_NO_SWIFTC, REASON_SIGN_FAILED,
)
from triphotos.plan import OVERRIDE_PROTECT, build_plan
from triphotos.reader import Asset

BASE = _dt.datetime(2024, 9, 9, 18, 0, 0, tzinfo=_dt.timezone.utc)


def photo(uuid, offset=0, **kw):
    kw.setdefault("kind", "photo")
    return Asset(uuid=uuid, date_created=BASE + _dt.timedelta(seconds=offset), **kw)


def plan_for(*uuids, overrides=None):
    assets = [photo(u, i) for i, u in enumerate(uuids)]
    by_uuid = {a.uuid: a for a in assets}
    from triphotos.grouping import Group, GroupSignals
    g = Group(group_id="g00001", group_key="k", kind="tight", confidence="high",
              asset_uuids=tuple(uuids), start=BASE, end=BASE,
              signals=GroupSignals(5.0, 5.0))
    sel = {}
    for i, u in enumerate(uuids):
        sel[u] = "delete" if i else "keep"      # keep the first, delete the rest
    return build_plan([g], by_uuid, sel, overrides=overrides)


# ---------------------------------------------------------------------------
# verifier output parsing
# ---------------------------------------------------------------------------


def test_parse_happy_path():
    text = json.dumps({"uuid": "A", "favorite": True, "isEdited": False, "exists": True}) + "\n" + \
           json.dumps({"uuid": "B", "favorite": False, "isEdited": True, "exists": True}) + "\n"
    states = parse_verifier_output(text)
    assert states["A"].favorite is True and states["A"].edited is False
    assert states["A"].verified and states["A"].exists
    assert states["B"].edited is True


def test_parse_is_defensive():
    states = parse_verifier_output(
        "not json\n"
        "{broken\n"
        "{} \n"
        '{"uuid":"ok","exists":1,"favorite":0,"isEdited":0}\n'
        '{"no-uuid-key":true}\n'
    )
    assert "ok" in states and states["ok"].exists
    assert "no-uuid-key" not in states


def test_parse_missing_fields_default_to_safe():
    states = parse_verifier_output('{"uuid":"X"}')
    s = states["X"]
    assert s.exists is False and s.favorite is False and s.edited is False
    assert s.protection_reason() == "missing"


def test_live_state_protection_reasons():
    assert LiveState("u", exists=True, favorite=True).protection_reason() == "favorite"
    assert LiveState("u", exists=True, edited=True).protection_reason() == "edited"
    assert LiveState("u", exists=True).protection_reason() is None
    assert LiveState("u", exists=False).protection_reason() == "missing"
    assert LiveState("u", verified=False).protection_reason() == "unverified"


def test_verifier_build_and_query(tmp_path, monkeypatch):
    """End to end against a stub swiftc that 'compiles' a JSON-echoing binary."""
    import os
    source = tmp_path / "verifier.swift"
    source.write_text("// stub\n")
    # the compiler output: a shell script that echoes JSON per uuid arg
    bin_path = tmp_path / "keepers-verifier"
    bin_path.write_text(
        "#!/bin/sh\n"
        'for u in "$@"; do echo "{\\"uuid\\":\\"$u\\",\\"exists\\":1,\\"favorite\\":0,\\"isEdited\\":0}"; done\n')
    bin_path.chmod(0o755)
    # a stub swiftc that "compiles" by copying the pre-built binary into place
    stub = tmp_path / "swiftc"
    stub.write_text("#!/bin/sh\ncp " + str(bin_path) + " $3 2>/dev/null\nexit 0\n")
    stub.chmod(0o755)
    monkeypatch.setenv("PATH", str(tmp_path) + ":" + os.getenv("PATH", ""))

    v = Verifier(tmp_path, source=source)
    avail = v.availability()
    assert avail.ok
    states = v.query(["AAA", "BBB"])
    assert len(states) == 2
    assert states["AAA"].exists and states["AAA"].verified


def test_verifier_builds_a_signed_bundle(tmp_path, monkeypatch):
    """PhotoKit rejects a bare swiftc output; it must be a signed .app.

    This is the regression that made the original verifier non-functional: it
    compiled a loose binary, which PhotoKit always refuses.
    """
    import os
    source = tmp_path / "verifier.swift"
    source.write_text("// v\n")
    stub_dir = tmp_path / "stub"
    stub_dir.mkdir()
    swiftc = stub_dir / "swiftc"
    # -O -o <out> <src>  =>  $3 is the output path
    swiftc.write_text("#!/bin/sh\nmkdir -p \"$(dirname $3)\"\ntouch $3\nexit 0\n")
    swiftc.chmod(0o755)
    codesign = stub_dir / "codesign"
    codesign.write_text("#!/bin/sh\nexit 0\n")
    codesign.chmod(0o755)
    monkeypatch.setenv("PATH", str(stub_dir) + ":" + os.getenv("PATH", ""))

    v = Verifier(tmp_path, source=source)
    avail = v.availability()
    assert avail.ok, avail.detail

    # the binary lives inside the bundle, next to an Info.plist
    assert v.bundle.name.endswith(".app")
    assert v.binary.exists()
    assert v.binary.parent.name == "MacOS"
    plist = v.bundle / "Contents" / "Info.plist"
    assert plist.exists()
    text = plist.read_text()
    # the usage string is what makes the TCC prompt possible at all
    assert "NSPhotoLibraryUsageDescription" in text
    assert "CFBundleExecutable" in text


def test_verifier_reports_codesign_failure(tmp_path, monkeypatch):
    import os
    source = tmp_path / "verifier.swift"
    source.write_text("// v\n")
    stub_dir = tmp_path / "stub"
    stub_dir.mkdir()
    swiftc = stub_dir / "swiftc"
    swiftc.write_text("#!/bin/sh\nmkdir -p \"$(dirname $3)\"\ntouch $3\nexit 0\n")
    swiftc.chmod(0o755)
    codesign = stub_dir / "codesign"
    codesign.write_text("#!/bin/sh\necho 'invalid format' >&2\nexit 1\n")
    codesign.chmod(0o755)
    monkeypatch.setenv("PATH", str(stub_dir) + ":" + os.getenv("PATH", ""))

    avail = Verifier(tmp_path, source=source).availability()
    assert not avail.ok and avail.reason == REASON_SIGN_FAILED
    assert "invalid format" in avail.detail


def test_verifier_binary_path_is_inside_bundle(tmp_path):
    source = tmp_path / "verifier.swift"
    source.write_text("// v\n")
    v = Verifier(tmp_path, source=source)
    assert str(v.binary).endswith(".app/Contents/MacOS/keepers-verifier")
    assert v.bundle in v.binary.parents


def test_verifier_build_rebuilds_when_source_newer(tmp_path, monkeypatch):
    import os
    source = tmp_path / "verifier.swift"
    source.write_text("// v1\n")
    bin_path = tmp_path / "keepers-verifier"
    # a stub swiftc on PATH that records how many times it was invoked
    stub = tmp_path / "swiftc"
    calls = {"n": 0}
    stub.write_text("#!/bin/sh\ntouch $3\nexit 0\n")
    stub.chmod(0o755)
    monkeypatch.setenv("PATH", str(tmp_path) + ":" + os.getenv("PATH", ""))
    real_run = __import__("subprocess").run
    def counting_run(cmd, *a, **kw):
        if cmd and os.path.basename(cmd[0]) == "swiftc":
            calls["n"] += 1
        return real_run(cmd, *a, **kw)
    monkeypatch.setattr("keepers.verifier.subprocess.run", counting_run)

    v = Verifier(tmp_path, source=source)
    v.availability()
    assert calls["n"] == 1
    v.availability()                # binary is current -> cached, no rebuild
    assert calls["n"] == 1
    source.write_text("// v2, newer\n")
    v.availability(force_rebuild=False)
    assert calls["n"] == 2          # stale source triggers a rebuild


def test_verifier_compile_failure(tmp_path, monkeypatch):
    import os
    source = tmp_path / "verifier.swift"
    source.write_text("// v\n")
    stub = tmp_path / "swiftc"
    stub.write_text("#!/bin/sh\necho boom >&2; exit 1\n")
    stub.chmod(0o755)
    monkeypatch.setenv("PATH", str(tmp_path) + ":" + os.getenv("PATH", ""))
    v = Verifier(tmp_path, source=source)
    avail = v.availability()
    assert not avail.ok and avail.reason == REASON_BUILD_FAILED
    assert "boom" in avail.detail
    # and query degrades to all-unverified, never a crash
    states = v.query(["A"])
    assert states["A"].verified is False


def test_verifier_missing_swiftc(tmp_path, monkeypatch):
    monkeypatch.setattr("keepers.verifier.shutil.which", lambda c: None)
    source = tmp_path / "verifier.swift"
    source.write_text("// v\n")
    v = Verifier(tmp_path, source=source)
    assert v.availability().reason == REASON_NO_SWIFTC


# ---------------------------------------------------------------------------
# commit flow
# ---------------------------------------------------------------------------


class FakeBridge(PhotosBridge):
    def __init__(self, visible=100, deleted_ok=True):
        self.visible = visible
        self.deleted_ok = deleted_ok
        self.open_calls = 0
        self.delete_calls = []
        super().__init__()

    def open_library(self, library_path): self.open_calls += 1
    def visible_count(self): return self.visible
    def delete_ids(self, uuids):
        self.delete_calls.append(list(uuids))
        return {u: "deleted" for u in uuids} if self.deleted_ok else {}


class FakeVerifier:
    def __init__(self, states): self.states = states
    def availability(self):
        from keepers.verifier import Availability
        return Availability(True, "ok", binary="fake")
    def query(self, uuids):
        return {u: self.states.get(u, LiveState(u, verified=False)) for u in uuids}


@pytest.fixture
def data_dir(tmp_path):
    d = tmp_path / "data"
    d.mkdir()
    return d


def lib_path(tmp_path):
    """A valid, existing library bundle path for the guard check (idempotent)."""
    p = tmp_path / "lib.photoslibrary"
    p.mkdir(exist_ok=True)
    return p


def test_commit_requires_confirmation(tmp_path):
    plan = plan_for("A", "B")
    c = Committer(FakeBridge(), FakeVerifier({}), data_dir=tmp_path)
    r = c.commit(plan, library=lib_path(tmp_path), confirmed=False)
    assert r.aborted_reason == ABORT_NOT_CONFIRMED
    assert r.deleted == []
    assert not r.ok


def test_commit_rejects_invalid_plan(tmp_path):
    # a plan with a protected favorite is invalid
    assets = [photo("fav", favorite=True), photo("b", 2)]
    from triphotos.grouping import Group, GroupSignals
    g = Group("g1", "k", "tight", "high", ("fav", "b"), BASE, BASE, GroupSignals(2, 2))
    by_uuid = {a.uuid: a for a in assets}
    bad_plan = build_plan([g], by_uuid, {"fav": "delete", "b": "keep"})
    c = Committer(FakeBridge(), FakeVerifier({}), data_dir=tmp_path)
    r = c.commit(bad_plan, library=lib_path(tmp_path), confirmed=True)
    assert r.aborted_reason == ABORT_PLAN_INVALID
    assert "delete_favorite" in r.abort_detail


def test_commit_blocked_when_verifier_unavailable(tmp_path, monkeypatch):
    monkeypatch.setattr("keepers.deleter.Verifier", lambda *a, **k: None)
    c = Committer(FakeBridge(), None, data_dir=tmp_path)   # no verifier
    plan = plan_for("A", "B")
    r = c.commit(plan, library=lib_path(tmp_path), confirmed=True,
                 reduced_protection=False)
    assert r.aborted_reason == ABORT_VERIFIER_UNAVAILABLE
    assert r.deleted == []
    # ...but reduced protection (explicit, logged) is the only bypass
    r2 = c.commit(plan, library=lib_path(tmp_path), confirmed=True,
                  reduced_protection=True)
    assert r2.ok and r2.reduced_protection


def test_commit_aborts_on_library_count_mismatch(tmp_path):
    bridge = FakeBridge(visible=999)
    c = Committer(bridge, FakeVerifier({}), data_dir=tmp_path)
    plan = plan_for("A", "B")
    r = c.commit(plan, library=lib_path(tmp_path), scan_count=100,
                 confirmed=True)
    assert r.aborted_reason == ABORT_LIBRARY_MISMATCH
    assert r.deleted == []
    assert bridge.delete_calls == []
    assert r.scan_count == 100 and r.visible_count == 999


def test_commit_skips_live_favorite_and_edited(tmp_path):
    # plan keeps A, deletes B and C; live state makes B a favorite and C edited
    states = {
        "B": LiveState("B", exists=True, favorite=True),   # favorited after scan
        "C": LiveState("C", exists=True, edited=True),     # edited after scan
        "D": LiveState("D", exists=True, favorite=False, edited=False),
    }
    bridge = FakeBridge(visible=4)
    c = Committer(bridge, FakeVerifier(states), data_dir=tmp_path)
    plan = plan_for("A", "B", "C", "D")   # keep A, delete B, C, D
    r = c.commit(plan, library=lib_path(tmp_path), scan_count=4, confirmed=True)
    assert r.ok
    assert r.deleted == ["D"]
    codes = {o.uuid: o.outcome for o in r.outcomes}
    assert codes["B"] == "skipped_favorite"
    assert codes["C"] == "skipped_edited"
    assert bridge.delete_calls == [["D"]]


def test_commit_override_allows_favorite_deletion(tmp_path):
    # plan keeps A, deletes B; B is favorited live, but the user set an override
    states = {"B": LiveState("B", exists=True, favorite=True),
              "C": LiveState("C", exists=True)}
    c = Committer(FakeBridge(visible=3), FakeVerifier(states), data_dir=tmp_path)
    plan = plan_for("A", "B", "C",
                    overrides={"B": {OVERRIDE_PROTECT}})
    r = c.commit(plan, library=lib_path(tmp_path), scan_count=3, confirmed=True,
                 per_item_overrides={"B": {OVERRIDE_PROTECT}})
    assert r.ok
    assert r.deleted == ["B", "C"]
    b_outcome = next(o for o in r.outcomes if o.uuid == "B")
    assert b_outcome.overrides == ["protect"]


def test_commit_skips_missing_and_unverified(tmp_path):
    # plan keeps A, deletes B and C; B is missing live, C the verifier can't answer
    states = {
        "B": LiveState("B", exists=False),
        "C": LiveState("C", verified=False),        # verifier did not answer
    }
    c = Committer(FakeBridge(visible=3), FakeVerifier(states), data_dir=tmp_path)
    plan = plan_for("A", "B", "C")
    r = c.commit(plan, library=lib_path(tmp_path), scan_count=3, confirmed=True)
    assert r.deleted == []
    codes = {o.uuid: o.outcome for o in r.outcomes}
    assert codes["B"] == "skipped_missing"
    assert codes["C"] == "skipped_unverified"


def test_commit_empty_plan_aborts(tmp_path):
    plan = plan_for("A")     # only one asset -> nothing to delete
    c = Committer(FakeBridge(), FakeVerifier({}), data_dir=tmp_path)
    r = c.commit(plan, library=lib_path(tmp_path), confirmed=True)
    assert r.aborted_reason == ABORT_EMPTY_PLAN


def test_commit_dry_run_deletes_nothing(tmp_path):
    states = {"B": LiveState("B", exists=True), "C": LiveState("C", exists=True)}
    bridge = FakeBridge(visible=3)
    c = Committer(bridge, FakeVerifier(states), data_dir=tmp_path)
    plan = plan_for("A", "B", "C")
    r = c.commit(plan, library=lib_path(tmp_path), scan_count=3, confirmed=True,
                 dry_run=True)
    assert r.ok
    assert r.deleted == []
    assert bridge.delete_calls == []
    assert len(r.outcomes) == 2 and all(o.outcome == "dry_run" for o in r.outcomes)


def test_deletion_log_is_written(tmp_path):
    states = {"B": LiveState("B", exists=True)}    # B is clean, delete it
    c = Committer(FakeBridge(visible=2), FakeVerifier(states), data_dir=tmp_path)
    plan = plan_for("A", "B")
    c.commit(plan, library=lib_path(tmp_path), scan_count=2, confirmed=True)
    log = tmp_path / "deletion-log.json"
    assert log.exists()
    entries = json.loads(log.read_text())
    assert len(entries) == 1
    entry = entries[0]
    assert entry["ok"] is True
    assert entry["deleted_count"] == 1
    assert entry["library"].endswith("lib.photoslibrary")
    # every outcome is present per uuid
    assert [o["outcome"] for o in entry["outcomes"]] == ["deleted"]
    assert not log.with_suffix(".json.tmp").exists()


def test_deletion_log_appends(tmp_path):
    states = {"B": LiveState("B", exists=True)}
    c = Committer(FakeBridge(visible=2), FakeVerifier(states), data_dir=tmp_path)
    for _ in range(2):
        c.commit(plan_for("A", "B"), library=lib_path(tmp_path),
                 scan_count=2, confirmed=True)
    entries = json.loads((tmp_path / "deletion-log.json").read_text())
    assert len(entries) == 2


def test_summary_is_human_readable(tmp_path):
    states = {"B": LiveState("B", exists=True), "C": LiveState("C", exists=True)}
    c = Committer(FakeBridge(visible=3), FakeVerifier(states), data_dir=tmp_path)
    r = c.commit(plan_for("A", "B", "C"), library=lib_path(tmp_path),
                 scan_count=3, confirmed=True)
    assert "2 deleted" in r.summary() and "0 failed" in r.summary()
    aborted = c.commit(plan_for("A", "B"), library=lib_path(tmp_path),
                       scan_count=1, confirmed=True)
    assert aborted.summary().startswith("Aborted")

# ---------------------------------------------------------------------------
# the real delete path: signed PhotoKit helper (Task 2 refuted AppleScript)
# ---------------------------------------------------------------------------


def test_bridge_deletes_via_helper(tmp_path):
    class FakeHelper:
        def __init__(self):
            self.calls = []

        def delete(self, uuids):
            self.calls.append(list(uuids))
            return {u: "deleted" for u in uuids}

    helper = FakeHelper()
    bridge = PhotosBridge(helper=helper)
    assert bridge.delete_ids(["A", "B"]) == {"A": "deleted", "B": "deleted"}
    assert bridge.delete_ids([]) == {}
    assert helper.calls == [["A", "B"]]      # empty batch never reaches Photos


def test_bridge_wraps_helper_failure_as_bridge_error():
    class Boom:
        def delete(self, uuids):
            raise HelperError("build_failed", "no swiftc here")

    with pytest.raises(BridgeError) as exc:
        PhotosBridge(helper=Boom()).delete_ids(["A"])
    assert "build_failed" in str(exc.value)


def test_helper_unavailability_records_errors_not_crash(tmp_path):
    """A broken helper must degrade to per-uuid error outcomes."""
    class BrokenBridge(PhotosBridge):
        def __init__(self):
            super().__init__(helper=object())      # any non-None helper

        def open_library(self, library_path): pass

        def visible_count(self): return 3

        def delete_ids(self, uuids):
            raise BridgeError("photo helper build_failed: swiftc missing")

    states = {"B": LiveState("B", exists=True), "C": LiveState("C", exists=True)}
    c = Committer(BrokenBridge(), FakeVerifier(states), data_dir=tmp_path)
    r = c.commit(plan_for("A", "B", "C"), library=lib_path(tmp_path),
                 scan_count=3, confirmed=True)
    assert r.deleted == []
    assert len(r.failed) == 2


def test_helper_delete_parses_after_lines(tmp_path, monkeypatch):
    out = ("AFTER A present=false\n"
           "AFTER B present=true\n"
           "summary: deleted=1 still_visible=1\n")
    monkeypatch.setattr(Helper, "_run", lambda self, mode, uuids: out)
    assert Helper(tmp_path).delete(["A", "B"]) == {"A": "deleted", "B": "missed"}


def test_helper_delete_unreported_uuid_is_error(tmp_path, monkeypatch):
    monkeypatch.setattr(Helper, "_run", lambda self, mode, uuids: "")
    assert Helper(tmp_path).delete(["Z"]) == {"Z": "error"}


# ---------------------------------------------------------------------------#
# commit progress callback (UX plan Task 6)
# ---------------------------------------------------------------------------#


def test_commit_progress_cb_is_called_per_batch(tmp_path):
    states = {f"U{i}": LiveState(f"U{i}", exists=True) for i in range(1, 7)}
    bridge = FakeBridge(visible=6)
    seen = []
    c = Committer(bridge, FakeVerifier(states), data_dir=tmp_path,
                  batch_size=2,
                  progress_cb=lambda done, total, deleted: seen.append((done, total, deleted)))
    plan = plan_for("A", *[f"U{i}" for i in range(1, 7)])
    r = c.commit(plan, library=lib_path(tmp_path), scan_count=6, confirmed=True)
    assert r.ok and r.deleted == [f"U{i}" for i in range(1, 7)]
    # 6 deletes in batches of 2 -> 3 progress calls
    assert len(seen) == 3
    assert seen[0] == (1, 3, 2)
    assert seen[-1] == (3, 3, 6)
