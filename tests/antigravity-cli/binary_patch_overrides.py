# Copyright (c) 2026 Bad3r
"""Check the forced native_memory, config_ask and remote_plugin_sync patches.

Reads manifest.json, unpatched and patched in the working directory.
"""

import json
from pathlib import Path

m = json.loads(Path("manifest.json").read_text())
patched_b = Path("patched").read_bytes()
unpatched_b = Path("unpatched").read_bytes()
edit_by_va = {e["vaddr"]: e for e in m["edits"]}
edits_by_va = {va: int(e["offset"], 16) for va, e in edit_by_va.items()}
assert "cave" not in m["discovered"], m["discovered"]
assert m["config"]["native_memory"] == "force-enable", m["config"]
assert m["config"]["config_ask"] == "force-disable", m["config"]
assert m["config"]["remote_plugin_sync"] == "force-disable", m["config"]
nm = m["discovered"]["native_memory"]
st_off = edits_by_va[nm["native_memory_status_fn"]]
assert patched_b[st_off : st_off + 7] == b"\xb0\x01\xb3\x01\x30\xc9\xc3", patched_b[
    st_off : st_off + 7
].hex()
av_off = edits_by_va[nm["native_memory_available_fn"]]
assert patched_b[av_off : av_off + 3] == b"\xb0\x01\xc3", patched_b[av_off : av_off + 3].hex()
ca = m["discovered"]["config_ask"]
assert len(ca["sites"]) == 9, ca["sites"]
for site in ca["sites"]:
    nil_edit = edit_by_va[site["nil_fallback_vaddr"]]
    assert nil_edit["orig"] == nil_edit["new"], (site["func"], nil_edit)
    nil_off = int(nil_edit["offset"], 16)
    nil_len = len(nil_edit["orig"]) // 2
    assert patched_b[nil_off : nil_off + nil_len] == unpatched_b[nil_off : nil_off + nil_len], site[
        "func"
    ]
    call_edit = edit_by_va[site["call_vaddr"]]
    call_off = int(call_edit["offset"], 16)
    call_new = bytes.fromhex(call_edit["new"])
    assert call_new in (b"\x31\xc0", b"\x31\xc0\x90"), (site["func"], call_new.hex())
    assert patched_b[call_off : call_off + len(call_new)] == call_new, site["func"]
rps_off = edits_by_va[m["discovered"]["remote_plugin_sync"]["remote_plugin_sync_enabled_fn"]]
assert patched_b[rps_off : rps_off + 3] == b"\x31\xc0\xc3", patched_b[rps_off : rps_off + 3].hex()
