#!/usr/bin/env python3
"""Verify inner PTY OSC bytes reach the actual outer Neovim TUI terminal."""
import errno
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import select
import struct
import subprocess
import tempfile
import termios
import time

ROOT = Path(__file__).resolve().parent.parent


def run(directory, requested, exit_kind="process"):
    directory.mkdir()
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 28, 100, 0, 0))
    env = dict(os.environ, TERM="xterm-256color", TASK_TOOLS_OSC_TEST_DIR=str(directory),
               TASK_TOOLS_OSC_ENABLED=str(int(requested)), TASK_TOOLS_OSC_EXIT=exit_kind,
               NVIM_LOG_FILE=str(directory / "nvim.log"))
    process = subprocess.Popen(
        [env.get("NVIM_BIN", "nvim"), "-u", "NONE", "-n", "-i", "NONE", "--noplugin",
         "-c", "lua dofile('tests/osc_tui.lua')"],
        cwd=ROOT, env=env, stdin=slave, stdout=slave, stderr=slave)
    os.close(slave)
    output, handled = bytearray(), set()
    deadline = time.monotonic() + 20
    try:
        # Drain through EOF, including the final ui_send flushed during shutdown.
        while time.monotonic() < deadline:
            if select.select([master], [], [], 0.02)[0]:
                try:
                    chunk = os.read(master, 65536)
                    if not chunk:
                        break
                    output.extend(chunk)
                except OSError as error:
                    if error.errno == errno.EIO:
                        break
                    raise
            stage_file = directory / "stage"
            stage = stage_file.read_text().strip() if stage_file.exists() else ""
            if stage in ("begin", "finish", "abort") and stage not in handled:
                os.write(master, stage.encode() + b"\r")
                handled.add(stage)
        process.wait(timeout=3)
        result_file, error_file = directory / "result", directory / "error"
        assert process.returncode == 0 and result_file.exists(), (
            error_file.read_text() if error_file.exists() else "OSC TUI failed without result")
        result = json.loads(result_file.read_text())
        sequences = [match.group(0) for match in re.finditer(rb"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)", output)
                     if match.group(0).startswith((b"\x1b]133;", b"\x1b]777;task-tools-private"))]
        expected = [b"\x1b]133;C;cmdline=task-tools-start\x1b\\", b"\x1b]133;D;7\x07",
                    b"\x1b]133;C;cmdline=task-tools-abort\x1b\\", b"\x1b]133;D\x1b\\"] if result["enabled"] else []
        assert sequences == expected, repr(sequences)
        assert handled == {"begin", "finish", "abort"}, repr(handled)
        print(f"PASS OSC TUI: requested={requested}, exit={exit_kind}, supported={result['supported']}, "
              f"forwarded={len(sequences)}")
    except BaseException:
        print(output.decode(errors="replace")[-4000:])
        raise
    finally:
        (directory / "outer-terminal.bin").write_bytes(output)
        if process.poll() is None:
            process.kill()
        process.wait()
        os.close(master)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="task-tools-osc-") as temporary:
        artifacts = Path(os.environ.get("NVIM_TEST_TMP", temporary))
        for enabled in (False, True):
            run(artifacts / ("osc-enabled" if enabled else "osc-disabled"), enabled)
        run(artifacts / "osc-editor-exit", True, "editor")
