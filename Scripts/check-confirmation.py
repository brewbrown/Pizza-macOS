#!/usr/bin/env python3
# SPDX-License-Identifier: MPL-2.0
"""Exercise the interactive parser with isolated pseudo-terminals, never the real helper."""
from pathlib import Path
import os
import pty
import select
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]


def test(binary, text, expected, use_tty):
    pid, main = pty.fork()
    if pid == 0:
        if use_tty:
            end = os.open("/dev/tty", os.O_RDONLY)
            os.dup2(end, 0)
            os.close(end)
        os.execl(binary, binary)
    try:
        output = b""
        delivered = False
        deadline = time.monotonic() + 7
        while time.monotonic() < deadline:
            if not select.select([main], [], [], 0.1)[0]:
                continue
            try:
                piece = os.read(main, 512)
            except OSError:
                break
            if not piece:
                break
            output += piece
            if not delivered and b"parser ready" in output:
                time.sleep(0.3)
                if text is not None:
                    os.write(main, text)
                delivered = True
    finally:
        os.close(main)
        _, status = os.waitpid(pid, 0)
    verdict = output.replace(b"\r", b"").splitlines()
    assert status == 0 and delivered and verdict[-1] == expected, (text, use_tty, status, verdict)


def run():
    assert os.geteuid() != 0
    with tempfile.TemporaryDirectory(prefix="pizza-tty-") as folder:
        work = Path(folder)
        # Isolate the exact confirmation function, shortening only its deadline.
        src = (ROOT / "Native/PizzaSession.swift").read_text()
        parser = src[src.index("    static func confirmed"):src.index("    static func main()")]
        assert "PizzaReadConfirmationByte" in parser and parser.count(".seconds(120)") == 1
        parser = parser.replace(".seconds(120)", ".seconds(2)")
        code = """import Foundation
import Darwin
func PizzaSessionStopped() -> Int32 { 0 }
struct SessionCommand { let confirmation = "75-80" }
func tr(_ message: String) -> String { message }
struct Mock {
""" + parser + """
}
print("parser ready")
print(Mock.confirmed(SessionCommand()) ? "accepted" : "cancelled")
"""
        mock = work / "input.swift"
        mock.write_text(code)
        binary = str(work / "test-input")
        subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-O", "-module-cache-path",
                        str(work / "modules"), "-import-objc-header", str(ROOT / "Native/Confirm.h"),
                        str(mock), "-o", binary], check=True)
        # This executable contains neither the preference API nor the control bridge.
        data = Path(binary).read_bytes()
        assert all(token not in data for token in (b"PizzaSessionChange", b"CFPreferencesSetValue", b"/usr/bin/sudo"))
        count = 0
        for reopen in (False, True):
            for text in (b"75-80\r", b"75-80\n"):
                test(binary, text, b"accepted", reopen)
                count += 1
            for text in (b"\r", b"75-DOWN\r", b"75-80 \r", "75–80\r".encode(), b"75-80", b"75-80xxxxxx\r", None):
                test(binary, text, b"cancelled", reopen)
                count += 1
        pipe = subprocess.run([binary], input=b"75-80\n", capture_output=True, timeout=4, check=True)
        assert pipe.stdout.splitlines()[-1] == b"cancelled"
        print(f"Passed {count} pseudo-terminal checks and 1 non-TTY refusal")


if __name__ == "__main__":
    run()
