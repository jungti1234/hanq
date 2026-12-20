import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

executable, directory = sys.argv[1:]
output = Path(directory) / "signal-profile.json"
process = subprocess.Popen([executable, "--signal-fixture", "--profile-basic-monitor", "full",
                            "--profile-basic-monitor-output", str(output.resolve())])
try:
    # Test-only process; no AppKit, accessibility, input source or key posting.
    time.sleep(0.3)
    process.send_signal(signal.SIGUSR1)
    time.sleep(0.2)
    assert not output.exists(), "no per-call or in-window output"
    process.send_signal(signal.SIGUSR2)
    end = time.monotonic() + 3
    while not output.exists() and time.monotonic() < end:
        time.sleep(0.02)
    data = json.loads(output.read_text())
    assert data["started"] and data["stopped"] and data["mode"] == "full"
    assert next(r for r in data["regions"] if r["region"] == "onsetTick")["calls"] > 0
    assert output.stat().st_mode & 0o777 == 0o600
    frozen = output.read_bytes()
    process.send_signal(signal.SIGUSR1)
    process.send_signal(signal.SIGUSR2)
    time.sleep(0.3)
    assert output.read_bytes() == frozen, "capture cannot reset or overwrite"
finally:
    process.terminate()
    process.wait(timeout=3)
print("PASS: explicit signal controls, deferred-only output, mode 0600 and immutable capture")
