#!/bin/sh
# Offline tests for lerp-share-picker IPC roundtrip and AppChooser portal wiring.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)

python3 - "$ROOT" <<'PY'
import ast
import json
import os
import pathlib
import socket
import subprocess
import sys
import tempfile
import threading

root = pathlib.Path(sys.argv[1])
picker = root / "bin" / "lerp-share-picker"
portal = root / "bin" / "lerp-portal-globalshortcuts"
setup = root / "bin" / "lerp-portal-setup"

# 1. Verify Python syntax and AppChooser interface registration.
for script in (picker, portal):
    ast.parse(script.read_text(encoding="utf-8"), str(script))

portal_src = portal.read_text(encoding="utf-8")
assert "org.freedesktop.impl.portal.AppChooser" in portal_src
assert "appchooser_prompt" in portal_src
assert "appchooser_result" in portal_src

setup_src = setup.read_text(encoding="utf-8")
assert "org.freedesktop.impl.portal.AppChooser=lerp" in setup_src

# 2. Live Unix socket roundtrip for lerp-share-picker (accept + cancel).
with tempfile.TemporaryDirectory(prefix="lerp-share-test-") as td:
    sock_path = os.path.join(td, "lerp-globalshortcuts.sock")
    received = []

    def run_server(accept: bool):
        if os.path.exists(sock_path):
            os.unlink(sock_path)
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(sock_path)
        srv.listen(1)
        conn, _ = srv.accept()
        with conn:
            data = conn.recv(65536).decode("utf-8").strip()
            msg = json.loads(data)
            received.append(msg)
            reply = {
                "type": "screencast_result",
                "requestId": msg["requestId"],
                "accepted": accept,
                "selection": "[SELECTION]r/screen:DP-1" if accept else "",
                "remember": True,
            }
            conn.sendall((json.dumps(reply) + "\n").encode("utf-8"))
        srv.close()

    env = dict(os.environ)
    env["XDG_RUNTIME_DIR"] = td
    env["XDPH_WINDOW_SHARING_LIST"] = "[HC>]42[HT>]kitty[HT>]Shell[HT>]0x1[HE>]"

    t1 = threading.Thread(target=run_server, args=(True,))
    t1.start()
    while not os.path.exists(sock_path):
        pass
    r1 = subprocess.run([sys.executable, str(picker)], env=env, capture_output=True, text=True, timeout=5)
    t1.join(timeout=5)
    assert r1.returncode == 0, f"expected exit 0, got {r1.returncode}: {r1.stderr}"
    assert r1.stdout.strip() == "[SELECTION]r/screen:DP-1"
    assert received[0]["type"] == "screencast_prompt"
    assert received[0]["windows"][0]["id"] == "42"

    t2 = threading.Thread(target=run_server, args=(False,))
    t2.start()
    while not os.path.exists(sock_path):
        pass
    r2 = subprocess.run([sys.executable, str(picker)], env=env, capture_output=True, text=True, timeout=5)
    t2.join(timeout=5)
    assert r2.returncode == 1, f"expected cancel exit 1, got {r2.returncode}"

print("share-picker: ok")
PY
