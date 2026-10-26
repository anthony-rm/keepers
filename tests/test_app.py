"""Task 8 — app shell tests (API + lifecycle, no window needed)."""

from __future__ import annotations

import json
import socket
import urllib.request
from pathlib import Path

import pytest

from keepers.app import SingleInstance, main, parse_args
from keepers.review import ReviewModel, validate_settings
from keepers.server import AppState, ServerThread, create_app, find_free_port


@pytest.fixture
def state(tmp_path):
    return AppState(data_dir=tmp_path / "Keepers")


@pytest.fixture
def client(state):
    app = create_app(state)
    app.testing = True
    return app.test_client()


def test_health_endpoint(client):
    res = client.get("/api/health")
    assert res.status_code == 200
    body = res.get_json()
    assert body["status"] == "ok"
    assert body["app"] == "Keepers"
    assert body["pid"] > 0
    assert body["uptime_s"] >= 0
    assert body["library_path"] is None
    assert body["db_copy_present"] is False
    assert body["scan"]["phase"] == "idle"


def test_health_reports_the_library_and_db_copy(client, state):
    state.library_path = "/tmp/Photothèque.photoslibrary"
    (state.data_dir / "Photos.sqlite").write_bytes(b"SQLite format 3")
    body = client.get("/api/health").get_json()
    assert body["library_path"].endswith("Photothèque.photoslibrary")
    assert body["db_copy_present"] is True
    assert body["data_dir_writable"] is True


def test_index_page_is_served(client):
    res = client.get("/")
    assert res.status_code == 200
    html = res.get_data(as_text=True)
    assert "Keepers" in html
    assert "/api/health" in html
    # the window must not present browser chrome concerns to the user
    assert "Recently Deleted" in html


def test_unknown_api_route_returns_json_404(client):
    res = client.get("/api/nope")
    assert res.status_code == 404
    assert res.get_json()["error"] == "not_found"


def test_app_state_creates_its_data_dir(tmp_path):
    state = AppState(data_dir=tmp_path / "new" / "nested")
    assert state.data_dir.is_dir()


def test_state_dir_override_via_env(monkeypatch, tmp_path):
    monkeypatch.setenv("KEEPERS_DATA_DIR", str(tmp_path / "custom"))
    assert AppState().data_dir == tmp_path / "custom"


def test_find_free_port_is_usable():
    port = find_free_port()
    assert isinstance(port, int) and port > 0
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.bind(("127.0.0.1", port))       # must not raise


def _no_proxy_opener():
    """macOS' system proxy settings leak into urllib and break 127.0.0.1 calls."""
    return urllib.request.build_opener(urllib.request.ProxyHandler({}))


def test_server_thread_serves_and_stops(state):
    app = create_app(state)
    server = ServerThread(app, port=0).start()
    try:
        assert server.url.startswith("http://127.0.0.1:")
        assert server.wait_until_ready()
        with _no_proxy_opener().open(server.url + "api/health", timeout=5) as res:
            body = json.loads(res.read())
        assert body["status"] == "ok"
    finally:
        server.stop()
    # the port must be released again -> no stray process/socket
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as sock:
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        sock.bind(("127.0.0.1", server.port))


def test_single_instance_lock(tmp_path):
    first = SingleInstance(tmp_path)
    second = SingleInstance(tmp_path)
    assert first.acquire() is True
    assert second.acquire() is False        # same process, second handle
    first.release()
    assert second.acquire() is True
    second.release()


def test_command_line_flags():
    args = parse_args(["--headless", "--port", "8123"])
    assert args.headless and args.port == 8123
    assert parse_args([]).port == 0


# ---------------------------------------------------------------------------#
# Settings round-trip (UX plan Task 2 — the settings probe's mirror)
# ---------------------------------------------------------------------------#


def test_validate_settings_rejects_loose_under_tight():
    assert validate_settings(30, 120, 4) is None
    assert validate_settings(60, 30, 4) == \
        "the loose window must be at least the tight window"


def test_settings_endpoint_is_default_before_a_scan(client):
    body = client.get("/api/settings").get_json()
    assert body["tight_seconds"] == 10.0
    assert body["loose_seconds"] == 60.0
    assert body["phash_max_distance"] == 10


def test_settings_round_trip_survives_a_restart(state, tmp_path):
    """POST persists into analysis.json; a fresh AppState GETs the same."""
    analysis = tmp_path / "Keepers" / "analysis.json"
    analysis.parent.mkdir(parents=True, exist_ok=True)
    analysis.write_text("{}")
    state.analysis_path.write_text("{}")
    app = create_app(state)
    app.testing = True
    c = app.test_client()
    res = c.post("/api/settings", json={"tight_seconds": 30,
                                        "loose_seconds": 120,
                                        "phash_max_distance": 4})
    assert res.status_code == 200
    assert res.get_json()["rescan_needed"] is True

    # a fresh AppState over the same dir = a simulated restart
    state2 = AppState(data_dir=state.data_dir)
    body = create_app(state2).test_client().get("/api/settings").get_json()
    assert body["tight_seconds"] == 30.0
    assert body["loose_seconds"] == 120.0
    assert body["phash_max_distance"] == 4


def test_settings_invalid_combo_returns_400_with_a_message(client):
    res = client.post("/api/settings", json={"tight_seconds": 60,
                                             "loose_seconds": 30,
                                             "phash_max_distance": 10})
    assert res.status_code == 400
    assert "loose window" in res.get_json()["error"]


def test_settings_rejects_non_numeric_values(client):
    res = client.post("/api/settings", json={"tight_seconds": "abc",
                                             "loose_seconds": 60,
                                             "phash_max_distance": 10})
    assert res.status_code == 400


def test_main_refuses_a_second_instance(tmp_path, monkeypatch, capsys):
    monkeypatch.setenv("KEEPERS_DATA_DIR", str(tmp_path))
    holder = SingleInstance(tmp_path)
    assert holder.acquire()
    try:
        assert main(["--headless", "--data-dir", str(tmp_path)]) == 1
        assert "already running" in capsys.readouterr().err
    finally:
        holder.release()


def test_python_m_keepers_serves_the_api(tmp_path):
    """Real subprocess: `python -m keepers --headless` must answer /api/health."""
    import subprocess
    import sys
    import time

    port = find_free_port()
    proc = subprocess.Popen(
        [sys.executable, "-m", "keepers", "--headless", "--port", str(port),
         "--data-dir", str(tmp_path / "data")],
        cwd=str(Path(__file__).resolve().parents[1]),
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    try:
        deadline = time.time() + 15
        last_error = None
        while time.time() < deadline:
            try:
                with _no_proxy_opener().open(
                        f"http://127.0.0.1:{port}/api/health", timeout=2) as res:
                    body = json.loads(res.read())
                assert body["status"] == "ok"
                break
            except Exception as exc:                      # not up yet
                last_error = exc
                time.sleep(0.25)
        else:
            output = proc.stdout.read() if proc.stdout else ""
            pytest.fail(f"server never answered: {last_error}\n{output}")
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()
    assert proc.returncode in (0, -15, 143)              # no crash, no stray process