"""Control this deployment through explicit Docker arguments inside Ubuntu."""

import sys

sys.dont_write_bytecode = True

import argparse
import json
import os
import select
import signal
import subprocess

from wsl_keeper import PROJECT, keeper_status


COMPOSE = [
    "/usr/bin/docker",
    "--host",
    "unix:///var/run/docker.sock",
    "compose",
    "--project-name",
    "rocketmq-lab-20261128",
    "--file",
    str(PROJECT / "docker-compose.yml"),
]


def stop_keeper():
    status = keeper_status()
    if status["state"] != "running":
        print("The project WSL keeper is already stopped.")
        return
    descriptor = os.pidfd_open(status["pid"])
    try:
        confirmed = keeper_status()
        if confirmed != status:
            raise RuntimeError("Keeper identity changed before shutdown. It was preserved.")
        signal.pidfd_send_signal(descriptor, signal.SIGTERM)
        exited, _, _ = select.select([descriptor], [], [], 10)
        if not exited:
            raise RuntimeError("The verified project keeper did not exit within 10 seconds.")
        print(f"Stopped project WSL keeper PID {status['pid']}.")
    finally:
        os.close(descriptor)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("keeper-status", "up", "stop"))
    arguments = parser.parse_args()
    if arguments.action == "keeper-status":
        print(json.dumps(keeper_status(), ensure_ascii=False))
        return
    if arguments.action == "up":
        subprocess.run(COMPOSE + ["up", "-d"], cwd=PROJECT, check=True)
        return
    subprocess.run(COMPOSE + ["stop"], cwd=PROJECT, check=True)
    stop_keeper()


if __name__ == "__main__":
    main()
