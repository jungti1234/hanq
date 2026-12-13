"""Exercise a scheduled update against a loopback appcast using Sparkle's standard driver."""
import base64
import http.server
import os
from pathlib import Path
import plistlib
import subprocess
import shutil
import sys
import tempfile
import threading
import uuid

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
sys.path.insert(0, str(REPO / "scripts"))
import compiler_session


class FeedHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.server.request_paths.append(self.path)
        if self.path != "/appcast.xml":
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header("Content-Type", "application/rss+xml")
        self.send_header("Content-Length", str(len(self.server.feed)))
        self.end_headers()
        self.wfile.write(self.server.feed)

    def log_message(self, format, *args):
        pass


def build_fixture(root, port):
    sparkle = Path(subprocess.check_output(["bash", "scripts/prepare-sparkle.sh"], cwd=REPO, text=True).strip())
    app = root / "HanQ Scheduled Update Trial.app" / "Contents"
    for folder in ["MacOS", "Frameworks", "Resources/Config.bundle/Contents"]:
        (app / folder).mkdir(parents=True)
    subprocess.run(["ditto", sparkle / "Sparkle.framework", app / "Frameworks/Sparkle.framework"], check=True)
    modules = [
        "AppUpdater", "DiagnosticArchiveFormat", "DiagnosticSharedStorage", "InputDiagnostics",
        "StatusItemController", "UpdatePolicy", "UpdatePolicyClient", "UserFacingText",
    ]
    sources = [REPO / "Sources/HanQ" / (name + ".swift") for name in modules]
    shutil.copy2(REPO / "Resources/HanQ-MenuBar-Template.pdf", app / "Resources")
    executable = app / "MacOS/HanQReminderTrial"
    subprocess.run(["swiftc", "-D", "HANQ_UPDATE_TESTING", "-module-cache-path", str(compiler_session.current()),
                    "-F", sparkle, "-framework", "Sparkle", "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                    *sources, HERE / "main.swift", "-o", executable], cwd=root, check=True)
    key = base64.b64encode(os.urandom(32)).decode()
    info = dict(CFBundleIdentifier="taek.in.hanq.trial.scheduled." + uuid.uuid4().hex,
                CFBundleName="HanQ Scheduled Update Trial", CFBundleExecutable="HanQReminderTrial",
                CFBundlePackageType="APPL", CFBundleVersion="1", CFBundleShortVersionString="0.1.0",
                CFBundleDevelopmentRegion="en", NSPrincipalClass="NSApplication", LSUIElement=True,
                LSMinimumSystemVersion="13.0", SUPublicEDKey=key, SUFeedURL=f"http://127.0.0.1:{port}/appcast.xml",
                SUEnableAutomaticChecks=False, SUAllowsAutomaticUpdates=False, SUEnableSystemProfiling=False,
                SUAutomaticallyUpdate=False, NSAppTransportSecurity={"NSAllowsLocalNetworking": True})
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    # Only .main configures Sparkle's feed. The policy transport is injected in main.swift.
    config = dict(info, SUFeedURL="https://example.invalid/appcast.xml", HanQPolicyURL="https://example.invalid/policy.json", HanQPolicyPublicKey=key)
    (app / "Resources/Config.bundle/Contents/Info.plist").write_bytes(plistlib.dumps(config))
    subprocess.run(["codesign", "--force", "--sign", "-", app.parent], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app.parent], check=True)
    return executable


def main():
    mode = sys.argv[1] if len(sys.argv) == 2 else "scheduled"
    if mode not in {"scheduled", "scheduled-menu", "scheduled-empty", "manual"}:
        raise SystemExit("Use scheduled, scheduled-menu, scheduled-empty or manual")
    with tempfile.TemporaryDirectory(prefix="hanq-scheduled-update-", dir="/private/tmp") as path:
        root = Path(path)
        if root.resolve() != root or root.stat().st_uid != os.getuid() or root.stat().st_mode & 0o777 != 0o700:
            raise RuntimeError("Invalid test workspace")
        for name in ["home", "tmp"]:
            (root / name).mkdir(mode=0o700)
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), FeedHandler) as server:
            port = server.server_port
            executable = build_fixture(root, port)
            server.request_paths = []
            signature = base64.b64encode(bytes(64)).decode()
            server.feed = f"""<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
<channel><title>Local test</title><item><title>0.8.7</title><sparkle:version>87</sparkle:version>
<sparkle:shortVersionString>0.8.7</sparkle:shortVersionString><enclosure url="http://127.0.0.1:{port}/never-install.zip"
type="application/octet-stream" length="123" sparkle:edSignature="{signature}"/></item></channel></rss>""".encode()
            if mode == "scheduled-empty":
                server.feed = b'<rss version="2.0"><channel><title>Empty test feed</title></channel></rss>'
            thread = threading.Thread(target=server.serve_forever, daemon=True)
            thread.start()
            try:
                env = dict(os.environ, HOME=str(root / "home"), CFFIXED_USER_HOME=str(root / "home"), TMPDIR=str(root / "tmp"))
                result = subprocess.run([executable, mode], cwd=root, env=env, timeout=35)
            finally:
                server.shutdown()
                thread.join()
            if result.returncode == 75:
                print("Trial deferred because the foreground changed or the permission panel is in active use", file=sys.stderr)
                raise SystemExit(75)
            result.check_returncode()
            if server.request_paths != ["/appcast.xml"]:
                raise RuntimeError("Unexpected HTTP requests: " + str(server.request_paths))


if __name__ == "__main__":
    if compiler_session.SESSION not in os.environ:
        sys.exit(compiler_session.run([sys.executable, "-B", str(Path(__file__).resolve()), *sys.argv[1:]]))
    main()
