# Copyright (c) 2026 Bad3r
"""Unit tests of the proxy addon without mitmproxy: pin, flags and guidelines.

The working directory holds the addon as proxy_overrides.py and the pin as
server-guidelines.sha256.
"""

import errno
import hashlib
import importlib.util
import json
import os
import tempfile
import types
from pathlib import Path
from typing import Any, Self

spec = importlib.util.spec_from_file_location("proxy_overrides", "proxy_overrides.py")
assert spec
assert spec.loader
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

pin = mod.read_pin("server-guidelines.sha256")
assert len(pin) == 64

# Mendel flag parsing and rewriting.
names = {"a", "b", "c", "d", "e", "f"}
spec = json.dumps({"a": False, "b": 42, "c": 1.5, "d": "hello", "e": "42", "f": "a,b=c"})
overrides = mod.parse_flag_overrides(spec)
assert set(overrides) == names, overrides
assert overrides["a"][:2] == ("boolValue", False)
assert overrides["b"][:2] == ("intValue", "42")
assert overrides["c"][:2] == ("floatValue", 1.5)
assert overrides["d"][:2] == ("stringValue", "hello")
assert overrides["e"][:2] == ("stringValue", "42")
assert overrides["f"][:2] == ("stringValue", "a,b=c")

cfg_body = {"experimentConfig": {"experimentFlags": [{"name": "a", "stringValue": "true"}]}}
changed = mod.rewrite_flags(cfg_body, "/v1alpha:fetchConfig", overrides)
assert set(changed) == names
flag_list = cfg_body["experimentConfig"]["experimentFlags"]
flags_by_name = {f["name"]: f for f in flag_list}
assert len(flag_list) == len(names), flag_list
assert set(flags_by_name) == names, flag_list
assert flags_by_name["a"] == {"name": "a", "stringValue": "false"}
assert flags_by_name["b"] == {"name": "b", "intValue": "42"}
assert flags_by_name["e"] == {"name": "e", "stringValue": "42"}
assert flags_by_name["f"] == {"name": "f", "stringValue": "a,b=c"}

# An int override keeps its decimal text when the server carries the flag as stringValue.
int_body = {"experimentConfig": {"experimentFlags": [{"name": "n", "stringValue": "3"}]}}
mod.rewrite_flags(int_body, "/v1alpha:fetchConfig", mod.parse_flag_overrides(json.dumps({"n": 7})))
assert int_body["experimentConfig"]["experimentFlags"] == [{"name": "n", "stringValue": "7"}], (
    int_body
)

# Guidelines check + strip + replace + drift detection.
sample_text = "pinned guidelines body"
sample_pin = hashlib.sha256(sample_text.encode("utf-8")).hexdigest()
ok_body = {
    "models": {
        "gemini-4-hydrogen-high": {
            "modelExperiments": {
                "experiments": {
                    mod.GUIDELINES_KEY: {"stringValue": sample_text},
                    "other-flag": {"boolValue": True},
                }
            }
        },
        "other-model": {"modelExperiments": {"experiments": {}}},
    }
}
problems, unpinned, found = mod.check_guidelines(ok_body, sample_pin, "strip")
assert problems == []
assert unpinned == {}
assert found == 1

# Extra template__* key fails drift check.
extra_body = {
    "models": {
        "m": {
            "modelExperiments": {
                "experiments": {
                    mod.GUIDELINES_KEY: {"stringValue": sample_text},
                    "template__system_prompts__identity": {"stringValue": "x"},
                }
            }
        }
    }
}
problems, _, _ = mod.check_guidelines(extra_body, sample_pin, "strip")
assert any("unpinned server template reference" in p for p in problems), problems

# Hash mismatch reports drift and returns unpinned text.
drift_body = {
    "models": {
        "m": {"modelExperiments": {"experiments": {mod.GUIDELINES_KEY: {"stringValue": "changed"}}}}
    }
}
problems, unpinned, found = mod.check_guidelines(drift_body, sample_pin, "strip")
assert len(problems) == 1
assert len(unpinned) == 1
assert found == 1

# Missing key fails in replacement-file mode.
problems, _, found = mod.check_guidelines({"models": {}}, sample_pin, "custom.tmpl")
assert len(problems) == 1
assert found == 0

# Strip deletes only the guidelines key.
touched = mod.rewrite_guidelines(ok_body, "strip")
assert touched == ["models.gemini-4-hydrogen-high"]
assert (
    mod.GUIDELINES_KEY
    not in ok_body["models"]["gemini-4-hydrogen-high"]["modelExperiments"]["experiments"]
)
assert ok_body["models"]["gemini-4-hydrogen-high"]["modelExperiments"]["experiments"][
    "other-flag"
] == {"boolValue": True}


# DevModeOverrides.response() on fake fetchAvailableModels flows; every blocked case
# must not forward the body.
class FakeResponse:
    """The parts of a mitmproxy response that the addon uses."""

    def __init__(self, status_code: int, text: str) -> None:
        """Keep the status and the body."""
        self.status_code = status_code
        self.text = text

    def get_text(self) -> str:
        """Return the body."""
        return self.text

    def set_text(self, text: str) -> None:
        """Replace the body."""
        self.text = text


mod.http = types.SimpleNamespace(
    Response=types.SimpleNamespace(make=lambda status, body, _headers: FakeResponse(status, body))
)
tmp = Path(tempfile.mkdtemp())
pin_file = tmp / "pin"
pin_file.write_text(sample_pin + "  guidelines.tmpl\n")
drift_name = "server-guidelines." + hashlib.sha256(b"changed").hexdigest()[:12] + ".tmpl"
blocked = "antigravity-proxy blocked fetchAvailableModels"


def configured(**opts: str) -> Any:  # noqa: ANN401 -- the module is loaded at run time.
    """Return the addon after configure() with these options."""
    options = {
        "flag_overrides": "",
        "guidelines_override": "strip",
        "guidelines_pin": str(pin_file),
        "guidelines_drift_dir": "",
        "ca_bundle_out": "",
        "spki_out": "",
        "system_ca_bundle": "",
        "stream_tap_log": "",
        **opts,
    }
    mod.ctx = types.SimpleNamespace(options=types.SimpleNamespace(**options))
    try:
        addon = mod.DevModeOverrides()
        addon.configure(set())
    finally:
        mod.ctx = None
    return addon


def respond(addon: Any, text: str) -> types.SimpleNamespace:  # noqa: ANN401
    """Pass a fetchAvailableModels response through the addon."""
    flow = types.SimpleNamespace(
        id="flow",
        request=types.SimpleNamespace(path=mod.MODELS_PATH),
        metadata={},
        response=FakeResponse(200, text),
    )
    addon.response(flow)
    return flow


def models_body(text: str) -> dict[str, Any]:
    """Return a response body whose guidelines are text."""
    return {
        "models": {
            "gemini-4-hydrogen-high": {
                "modelExperiments": {
                    "experiments": {
                        mod.GUIDELINES_KEY: {"stringValue": text},
                        "other-flag": {"boolValue": True},
                    }
                }
            },
            "other-model": {"modelExperiments": {"experiments": {}}},
        }
    }


def assert_blocked(flow: types.SimpleNamespace, reason: str) -> None:
    """Check that the response became an error that names the reason."""
    assert flow.response.status_code == 502, (flow.response.status_code, flow.response.text)
    assert blocked in flow.response.text, flow.response.text
    assert reason in flow.response.text, flow.response.text


# Strip mode blocks drift and saves the server template.
drift_dir = tmp / "drift-strip"
flow = respond(configured(guidelines_drift_dir=str(drift_dir)), json.dumps(models_body("changed")))
assert_blocked(flow, "!= pinned")
assert (drift_dir / drift_name).read_text() == "changed"

# Strip mode with the pinned template removes only the guidelines key.
flow = respond(configured(), json.dumps(models_body(sample_text)))
assert flow.response.status_code == 200, flow.response.text
experiments = json.loads(flow.response.text)["models"]["gemini-4-hydrogen-high"][
    "modelExperiments"
]["experiments"]
assert experiments == {"other-flag": {"boolValue": True}}, experiments
assert flow.metadata["guidelines_override"]["targets"] == ["models.gemini-4-hydrogen-high"]

# An unreadable pin blocks even a body without guidelines.
flow = respond(configured(guidelines_pin=str(tmp / "missing-pin")), json.dumps({"models": {}}))
assert_blocked(flow, "cannot read guidelines_pin")

# A non-JSON body is blocked.
flow = respond(configured(), "<html>")
assert_blocked(flow, "not JSON")

# Null mode still enforces the pin and saves drift.
drift_dir = tmp / "drift-null"
flow = respond(
    configured(guidelines_override="", guidelines_drift_dir=str(drift_dir)),
    json.dumps(models_body("changed")),
)
assert_blocked(flow, "!= pinned")
assert (drift_dir / drift_name).read_text() == "changed"

# Null mode passes the pinned template through unchanged.
text = json.dumps(models_body(sample_text))
flow = respond(configured(guidelines_override=""), text)
assert flow.response.status_code == 200, flow.response.text
assert flow.response.text == text, flow.response.text

# Null mode with an unreadable pin blocks.
flow = respond(
    configured(guidelines_override="", guidelines_pin=str(tmp / "missing-pin")),
    json.dumps(models_body(sample_text)),
)
assert_blocked(flow, "cannot read guidelines_pin")

# Null mode with a valid pin passes a body without the guidelines key through unchanged.
text = json.dumps({"models": {"other-model": {"modelExperiments": {"experiments": {}}}}})
flow = respond(configured(guidelines_override=""), text)
assert flow.response.status_code == 200, flow.response.text
assert flow.response.text == text, flow.response.text

# A drift save that fails still blocks.
not_dir = tmp / "not-a-dir"
not_dir.write_text("")
flow = respond(configured(guidelines_drift_dir=str(not_dir)), json.dumps(models_body("changed")))
assert_blocked(flow, "cannot save server template")


# A drift write that fails partway blocks and leaves nothing in the drift dir.
class FailingWriter:
    """A file whose disk is full."""

    def __init__(self, fd: int) -> None:
        """Keep the descriptor to close it."""
        self.fd = fd

    def __enter__(self) -> Self:
        """Open nothing more."""
        return self

    def __exit__(self, *exc: object) -> None:
        """Close the descriptor and let the error pass."""
        mod.os.close(self.fd)

    def write(self, _data: str) -> None:
        """Fail like a write to a full disk."""
        raise OSError(errno.ENOSPC, os.strerror(errno.ENOSPC))


drift_dir = tmp / "drift-partial"
real_fdopen = mod.os.fdopen
mod.os.fdopen = lambda fd, *_args, **_kwargs: FailingWriter(fd)
try:
    flow = respond(
        configured(guidelines_drift_dir=str(drift_dir)), json.dumps(models_body("changed"))
    )
finally:
    mod.os.fdopen = real_fdopen
assert_blocked(flow, "cannot save server template: [Errno 28] No space left on device")
assert list(drift_dir.iterdir()) == [], list(drift_dir.iterdir())

# An exception inside the check blocks: a lone surrogate escape cannot be hashed as UTF-8.
surrogate = json.dumps(models_body("SURROGATE")).replace("SURROGATE", "\\ud800")
flow = respond(configured(), surrogate)
assert_blocked(flow, "guidelines check failed")

# Invalid flag_overrides are recorded in configure() and stop startup in running() before READY=1.
for bad in ("not json", "[1]", '{"x": null}', '{"x": NaN}', '{"x": 1e999}'):
    addon = configured(flag_overrides=bad)
    assert addon.overrides == {}, (bad, addon.overrides)
    assert addon.flag_overrides_error.startswith("invalid flag_overrides"), bad
    stopped: list[bool] = []
    mod.ctx = types.SimpleNamespace(
        master=types.SimpleNamespace(shutdown=lambda stopped=stopped: stopped.append(True))
    )
    try:
        addon.running()
    finally:
        mod.ctx = None
    assert stopped == [True], bad
