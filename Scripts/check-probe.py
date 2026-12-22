# SPDX-License-Identifier: MPL-2.0
"""Exercise offline paths only. No battery or Shortcuts access."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

def run(*args, success=True):
    result = subprocess.run([sys.argv[1], *args], capture_output=True, timeout=15)
    if (result.returncode == 0) != success:
        raise RuntimeError(f"Unexpected status {result.returncode} for {args}")
    return result.stdout

for flag in ("--help", "-h"):
    help_text = run(flag)
    for option in (b"--assess", b"--target", b"--check-shortcuts", b"--help"):
        if option not in help_text:
            raise RuntimeError(f"Missing option {option}")

with tempfile.TemporaryDirectory() as folder:
    path = Path(folder) / "sample.jsonl"
    sample = dict(date="2025-01-01T00:00:00Z", percent=55, onAC=True, charging=False)
    path.write_text(json.dumps(sample) + "\n")
    for options, target in [((), 60), (("--target", "55"), 55), (("--target", "40"), 40)]:
        result = json.loads(run("--assess", path, *options))
        if result["target"] != target or result["status"] != "inconclusive":
            raise RuntimeError("Unexpected single-row assessment")
    run("--assess", path, "--target", "80", success=False)
    run("--assess", path, "--switching-observed", "--no-switching-confirmed", success=False)
    sample["trialTarget"] = 55
    path.write_text(json.dumps(sample) + "\n")
    if json.loads(run("--assess", path))["target"] != 55:
        raise RuntimeError("Stored target was ignored")
    run("--assess", path, "--target", "60", success=False)
print("PASS pizza-probe help and offline assessments")
