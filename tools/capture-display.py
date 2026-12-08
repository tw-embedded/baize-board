#!/usr/bin/env python3

import argparse
import datetime
import json
import pathlib
import socket


def read_message(stream):
    line = stream.readline()
    if not line:
        raise RuntimeError("QMP connection closed before responding")
    message = json.loads(line)
    if not isinstance(message, dict):
        raise RuntimeError("Invalid QMP message")
    return message


def execute(stream, command, arguments=None):
    request = {"execute": command, "id": command}
    if arguments is not None:
        request["arguments"] = arguments
    stream.write(json.dumps(request) + "\n")
    stream.flush()
    while True:
        response = read_message(stream)
        if "event" in response:
            continue
        if response.get("id") != command:
            raise RuntimeError(f"Unexpected QMP response: {response}")
        if "error" in response:
            raise RuntimeError(f"{command} failed: {response['error']}")
        if "return" not in response:
            raise RuntimeError(f"Invalid QMP response: {response}")
        return response["return"]


def main():
    log_dir = pathlib.Path(__file__).resolve().parent.parent / "_cache" / "log"
    parser = argparse.ArgumentParser(
        description="Capture both GPU framebuffers from a running ./run.sh u."
    )
    parser.add_argument("--socket", type=pathlib.Path, default=log_dir / "qemu-qmp.sock")
    parser.add_argument(
        "--output",
        type=pathlib.Path,
        default=log_dir / datetime.datetime.now().strftime("display-capture-%Y%m%d-%H%M%S-%f"),
        help="New output directory; existing directories are not overwritten",
    )
    args = parser.parse_args()
    output = args.output.resolve()

    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as connection:
            connection.settimeout(30)
            connection.connect(str(args.socket))
            with connection.makefile("rw", encoding="utf-8") as stream:
                if "QMP" not in read_message(stream):
                    raise RuntimeError("Server did not send a QMP greeting")
                execute(stream, "qmp_capabilities")
                output.mkdir(parents=True, exist_ok=False)
                print(f"Saving capture to {output}", flush=True)

                status = execute(stream, "query-status")
                (output / "qemu-status.json").write_text(
                    json.dumps(status, indent=2) + "\n", encoding="utf-8"
                )
                devices = execute(
                    stream, "human-monitor-command", {"command-line": "info qtree"}
                )
                if not isinstance(devices, str):
                    raise RuntimeError("QMP returned invalid device information")
                (output / "qemu-devices.txt").write_text(devices, encoding="utf-8")

                for device in ("linux-gpu", "android-gpu"):
                    execute(
                        stream,
                        "screendump",
                        {
                            "filename": str(output / f"{device}.png"),
                            "device": device,
                            "head": 0,
                            "format": "png",
                        },
                    )
        print("Captured linux-gpu.png, android-gpu.png and QEMU device/status information.")
    except (OSError, ValueError, RuntimeError) as error:
        parser.exit(1, f"ERROR: {error}\n")


if __name__ == "__main__":
    main()
