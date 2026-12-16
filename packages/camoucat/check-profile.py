# Copyright (c) 2026 Bad3r
"""Check the browser's update and telemetry switches and its profile data across a restart."""

import argparse
import json
import os
import socket
import subprocess
import tempfile
import time
from pathlib import Path
from typing import Any

OFF_PREFS = [
    "extensions.update.enabled",
    "extensions.systemAddon.update.enabled",
    "toolkit.telemetry.enabled",
    "datareporting.healthreport.uploadEnabled",
    "app.normandy.enabled",
    "app.shield.optoutstudies.enabled",
]

STATE = """
const OFF_PREFS = %s;

return (async () => {
  const {SearchService} = ChromeUtils.importESModule("moz-src:///toolkit/components/search/SearchService.sys.mjs");
  const {PlacesUtils} = ChromeUtils.importESModule("resource://gre/modules/PlacesUtils.sys.mjs");
  const {AppConstants} = ChromeUtils.importESModule("resource://gre/modules/AppConstants.sys.mjs");
  await SearchService.init();
  return {
    searchReady: SearchService.hasSuccessfullyInitialized,
    cookie: Services.cookies.cookies.find(
      c => c.host === "packaging.example" && c.name === "preserved")?.value,
    bookmark: (await PlacesUtils.bookmarks.fetch({url: "https://packaging.example/preserved"}))?.title,
    preference: Services.prefs.getStringPref("camoucat.packaging.preserved", ""),
    updater: AppConstants.MOZ_UPDATER,
    telemetryReporting: AppConstants.MOZ_TELEMETRY_REPORTING,
    off: Object.fromEntries(OFF_PREFS.map(name => [name, Services.prefs.getBoolPref(name, true)])),
  };
})();
"""

SEED = """
return (async () => {
  const {PlacesUtils} = ChromeUtils.importESModule("resource://gre/modules/PlacesUtils.sys.mjs");
  Services.cookies.add("packaging.example", "/", "preserved", "cookie-fixture",
    true, true, false, Date.now() + 3600000, {},
    Ci.nsICookie.SAMESITE_LAX, Ci.nsICookie.SCHEME_HTTPS);
  await PlacesUtils.bookmarks.insert({parentGuid: PlacesUtils.bookmarks.unfiledGuid,
    url: "https://packaging.example/preserved", title: "bookmark-fixture"});
  Services.prefs.setStringPref("camoucat.packaging.preserved", "preference-fixture");
  return true;
})();
"""


def require(condition: bool, message: str) -> None:  # noqa: FBT001
    """Fail with the observed contract violation."""
    if not condition:
        raise RuntimeError(message)


class Browser:
    """A disposable headless browser and its privileged Marionette connection."""

    def __init__(self, executable: str, root: Path, name: str) -> None:
        """Start on the fixture profile, leaving the user's environment untouched."""
        with socket.socket() as reservation:
            reservation.bind(("127.0.0.1", 0))
            port = reservation.getsockname()[1]
        profile = root / "profile"
        profile.mkdir(exist_ok=True)
        (profile / "user.js").write_text(f'user_pref("marionette.port", {port});\n')
        self.log_path = root / f"{name}.log"
        self.sequence = 0
        with self.log_path.open("w") as log:
            self.process = subprocess.Popen(
                [
                    executable,
                    "--headless",
                    "--no-remote",
                    "--profile",
                    str(profile),
                    "--marionette",
                    "--remote-allow-system-access",
                    "about:blank",
                ],
                env={
                    **os.environ,
                    "HOME": str(root),
                    "XDG_CACHE_HOME": str(root / "cache"),
                    # Firefox 159 grants chrome-context Marionette only with it.
                    "MOZ_REMOTE_ALLOW_SYSTEM_ACCESS": "1",
                },
                stdout=log,
                stderr=subprocess.STDOUT,
            )
        try:
            until = time.monotonic() + 30
            while True:
                try:
                    self.sock = socket.create_connection(("127.0.0.1", port), timeout=1)
                    break
                except OSError:
                    if self.process.poll() is not None or time.monotonic() >= until:
                        raise
                    time.sleep(0.1)
            self.sock.settimeout(30)
            self.receive()
            self.call("WebDriver:NewSession", {"capabilities": {}})
            self.call("Marionette:SetContext", {"value": "chrome"})
        except BaseException:
            self.stop()
            raise

    def receive(self) -> Any:  # noqa: ANN401
        """Read one length-prefixed JSON message."""
        header = bytearray()
        while not header.endswith(b":"):
            chunk = self.sock.recv(1)
            if not chunk:
                msg = "Marionette closed the connection"
                raise ConnectionError(msg)
            header.extend(chunk)
        size = int(header[:-1])
        body = bytearray()
        while len(body) < size:
            chunk = self.sock.recv(size - len(body))
            if not chunk:
                msg = "Marionette closed the connection within a message"
                raise ConnectionError(msg)
            body.extend(chunk)
        return json.loads(body)

    def call(self, command: str, parameters: dict[str, Any]) -> Any:  # noqa: ANN401
        """Issue a command and surface protocol errors."""
        self.sequence += 1
        payload = json.dumps([0, self.sequence, command, parameters]).encode()
        self.sock.sendall(str(len(payload)).encode() + b":" + payload)
        reply = self.receive()
        require(reply[:2] == [1, self.sequence], f"Unexpected Marionette reply: {reply}")
        require(reply[2] is None, f"{command}: {reply[2]}")
        return reply[3]

    def js(self, script: str) -> Any:  # noqa: ANN401
        """Evaluate an awaited script in the browser's privileged context."""
        return self.call("WebDriver:ExecuteScript", {"script": script, "args": []})["value"]

    def stop(self) -> None:
        """Reap only this fixture's browser, including on a failed check."""
        if hasattr(self, "sock"):
            self.sock.close()
        if self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()
        print(self.log_path.read_text())

    def quit(self) -> None:
        """Close normally so the next launch checks saved data."""
        self.call("Marionette:Quit", {"flags": ["eAttemptQuit"]})
        require(self.process.wait(timeout=30) == 0, "The fixture browser did not close cleanly")


def check(state: dict[str, Any]) -> None:
    """Require the build's update and telemetry switches off, as it shipped them."""
    require(not state["updater"], "The build includes the application updater")
    require(not state["telemetryReporting"], "The build reports telemetry")
    on = [name for name, value in state["off"].items() if value]
    require(not on, f"Preferences are on: {on}")


def main() -> None:
    """Check a fresh profile, or one an older package seeded, across a restart."""
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable")
    parser.add_argument("--seed-binary")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="camoucat-profile-") as temporary:
        root = Path(temporary)
        for name, executable in (
            ("first", args.seed_binary or args.executable),
            ("restart", args.executable),
        ):
            browser = Browser(executable, root, name)
            try:
                state = browser.js(STATE % json.dumps(OFF_PREFS))
                print(name, json.dumps(state, sort_keys=True))
                require(state["searchReady"], "The search service did not initialize")
                check(state)
                if name == "first":
                    browser.js(SEED)
                else:
                    for key in ("cookie", "bookmark", "preference"):
                        require(state.get(key) == f"{key}-fixture", f"The saved {key} was lost")
                browser.quit()
            finally:
                browser.stop()
            log = browser.log_path.read_text()
            require(
                "failure initializing search" not in log,
                "The browser logged: failure initializing search",
            )
    print("PASS: updates and telemetry off, search and saved profile data across a restart")


if __name__ == "__main__":
    main()
