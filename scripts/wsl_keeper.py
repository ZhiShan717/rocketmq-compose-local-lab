"""Keep this project's WSL invocation alive until its verified helper is stopped."""

import sys

sys.dont_write_bytecode = True

import argparse
import fcntl
import json
import os
from pathlib import Path
import select
import signal
import threading


PROJECT = Path(__file__).resolve().parent.parent
SCRIPT = Path(__file__).resolve()
RUNTIME = PROJECT / ".runtime"
METADATA = RUNTIME / "keeper.json"
PID_FILE = RUNTIME / "helper.pid"


def process_start_ticks(pid):
    fields = (Path("/proc") / str(pid) / "stat").read_text().rsplit(")", 1)[1].split()
    return fields[19]


def keeper_status():
    if not METADATA.is_file():
        return {"state": "stopped"}
    metadata = json.loads(METADATA.read_text(encoding="utf-8"))
    pid = int(metadata["pid"])
    try:
        process = Path("/proc") / str(pid)
        arguments = process.joinpath("cmdline").read_bytes().rstrip(b"\0").split(b"\0")
        arguments = [argument.decode("utf-8") for argument in arguments]
        executable = process.joinpath("exe").resolve(strict=True)
        start_ticks = process_start_ticks(pid)
    except (FileNotFoundError, ProcessLookupError):
        return {"state": "stopped"}
    expected_arguments = [str(SCRIPT), "--token", metadata["token"]]
    if (
        executable != Path(sys.executable).resolve()
        or arguments[1:] != expected_arguments
        or start_ticks != metadata["start_ticks"]
        or metadata["script"] != str(SCRIPT)
        or not PID_FILE.is_file()
        or PID_FILE.read_text().strip() != str(pid)
    ):
        raise RuntimeError("Keeper metadata refers to a different process. It was preserved.")
    return {"state": "running", **metadata}


def write_json_atomically(path, value):
    temporary = path.with_name(path.name + f".{os.getpid()}.tmp")
    try:
        temporary.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
        temporary.replace(path)
    finally:
        temporary.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--token", required=True)
    parser.add_argument("--attach", action="store_true")
    arguments = parser.parse_args()

    if arguments.attach:
        status = keeper_status()
        if status["state"] != "running" or status["token"] != arguments.token:
            raise RuntimeError("The keeper to attach to is no longer running.")
        descriptor = os.pidfd_open(status["pid"])
        try:
            confirmed = keeper_status()
            if confirmed.get("token") != arguments.token or confirmed.get("pid") != status["pid"]:
                raise RuntimeError("Keeper identity changed while attaching.")
            select.select([descriptor], [], [])
        finally:
            os.close(descriptor)
        return

    RUNTIME.mkdir(exist_ok=True)
    (RUNTIME / ".gitignore").write_text("*\n", encoding="utf-8")
    with (RUNTIME / "keeper.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        current = keeper_status()
        if current["state"] == "running":
            raise RuntimeError("A verified keeper is already running.")
        stop = threading.Event()
        signal.signal(signal.SIGTERM, lambda *_: stop.set())
        signal.signal(signal.SIGINT, lambda *_: stop.set())
        metadata = {
            "pid": os.getpid(),
            "start_ticks": process_start_ticks(os.getpid()),
            "script": str(SCRIPT),
            "token": arguments.token,
        }
        PID_FILE.write_text(str(os.getpid()) + "\n", encoding="utf-8")
        write_json_atomically(METADATA, metadata)
        try:
            stop.wait()
        finally:
            if METADATA.is_file():
                recorded = json.loads(METADATA.read_text(encoding="utf-8"))
                if recorded.get("pid") == os.getpid() and recorded.get("token") == arguments.token:
                    METADATA.unlink()
                    PID_FILE.unlink(missing_ok=True)


if __name__ == "__main__":
    main()
