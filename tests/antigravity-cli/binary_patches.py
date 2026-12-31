# Copyright (c) 2026 Bad3r
"""Check the bytes that the default patch sets changed against the manifest.

Reads manifest.json, unpatched and patched in the working directory.
"""

import json
import struct
from pathlib import Path

m = json.loads(Path("manifest.json").read_text())
unpatched_b = Path("unpatched").read_bytes()
patched_b = Path("patched").read_bytes()
edits_by_va = {e["vaddr"]: int(e["offset"], 16) for e in m["edits"]}


def lea_target(buf: bytes, off: int, va: int, prefix: bytes) -> int:
    """Return the address that the RIP-relative LEA at off loads."""
    assert buf[off : off + 3] == prefix, (hex(off), buf[off : off + 3].hex())
    return va + 7 + struct.unpack_from("<i", buf, off + 3)[0]


# static_prompts routes every listed pure-static PromptSection.Content through
# TemplateSource{}, hooks loadEmbeddedTemplate into the cave, and script_guard replaces
# CheckScriptGuard.
sp = m["discovered"]["static_prompts"]
template_source_itab = int(sp["template_source_itab"], 16)
template_source_zero = int(sp["template_source_zero"], 16)
for entry in sp["entries"]:
    va = int(entry["content_vaddr"], 16)
    off = edits_by_va[entry["content_vaddr"]]
    static_addr = int(entry["static_addr"], 16)
    assert lea_target(patched_b, off, va, b"\x48\x8d\x05") == template_source_itab, entry["name"]
    assert lea_target(patched_b, off + 7, va + 7, b"\x48\x8d\x1d") == template_source_zero, entry[
        "name"
    ]
    assert patched_b[off + 14] == 0xC3, entry["name"]
    assert lea_target(unpatched_b, off + 7, va + 7, b"\x48\x8d\x1d") == static_addr, entry["name"]

hook_va = int(sp["embed_read_hook"], 16)
hook_off = edits_by_va[sp["embed_read_hook"]]
assert patched_b[hook_off] == 0xE9
cave_target = hook_va + 5 + struct.unpack_from("<i", patched_b, hook_off + 1)[0]
cave_lo, cave_hi = (int(x, 16) for x in m["discovered"]["cave"])
assert cave_lo <= cave_target < cave_hi, hex(cave_target)

tj_va = m["discovered"]["script_guard"]["check_script_guard_call"]
tj_off = edits_by_va[tj_va]
assert patched_b[tj_off : tj_off + 5] == b"\x31\xc0\x0f\x1f\x00", patched_b[
    tj_off : tj_off + 5
].hex()

# raw_prompts bypasses detectTemplateDir skip and hooks ResolveContent,
# GetSystemPromptStringWithData, teamwork.buildAgentItemWithDefaultTier, and
# owl/common.BuildAgent into the cave.
rp = m["discovered"]["raw_prompts"]
gate_off = edits_by_va[rp["new_template_provider_gate"]]
assert unpatched_b[gate_off : gate_off + 3] == b"\x80\x38\x00", unpatched_b[
    gate_off : gate_off + 3
].hex()
assert patched_b[gate_off : gate_off + 3] == b"\xc6\x00\x01", patched_b[
    gate_off : gate_off + 3
].hex()
for hook_key in (
    "resolve_raw_hook",
    "resolve_post_load_hook",
    "subdir_switch_hook",
    "teamwork_agent_hook",
    "owl_agent_hook",
):
    h_va = int(rp[hook_key], 16)
    h_off = edits_by_va[rp[hook_key]]
    assert patched_b[h_off] == 0xE9, hook_key
    target = h_va + 5 + struct.unpack_from("<i", patched_b, h_off + 1)[0]
    assert cave_lo <= target < cave_hi, (hook_key, hex(target))

# risk_monitors bypasses jetski.getMendelConfig in jetski.getMonitorsConfig.
assert m["config"]["risk_monitors"] == "disable", m["config"]
rm_branch_off = edits_by_va[m["discovered"]["risk_monitors"]["get_monitors_config_branch"]]
assert unpatched_b[rm_branch_off] == 0x74, hex(unpatched_b[rm_branch_off])
assert patched_b[rm_branch_off] == 0xEB, hex(patched_b[rm_branch_off])

# hooks discovers prehooks/posthooks constructors with upstream steer_framing.
hk = m["discovered"]["hooks"]
hook_keys = {h["key"] for h in hk["registered_hooks"]}
assert {"content_filter_check", "ambient_memory"} <= hook_keys, sorted(hook_keys)
assert m["config"]["hooks"]["steer_framing"] == "upstream", m["config"]["hooks"]

# builtins ungates all Mendel-gated built-in skills and plugins (both
# map-registered gate clears in builtin.init and direct RegisterGated calls).
bi = m["discovered"]["builtins"]
skill_names = {s["name"] for s in bi["skills"]}
assert {"native_swarm", "swarm"} <= skill_names, sorted(skill_names)
assert bi["agent_predicates"], "expected discovered agent_predicates"
assert bi["teamwork_agents"], "expected discovered teamwork_agents"
assert bi["mixin_sections"], "expected discovered mixin_sections"
assert bi["ungated_skill_calls"], "expected ungated_skill_calls"
reg_va = int(bi["builtin_register"], 16)
edits_list = m["edits"]
edit_idx_by_va = {e["vaddr"]: i for i, e in enumerate(edits_list)}
ungated_addrs = {int(v, 16) for v in bi["ungated_skill_calls"]}
sorted_ungated_addrs = sorted(ungated_addrs)
seen_direct = 0
seen_map = 0
for va_str in bi["ungated_skill_calls"]:
    u_va = int(va_str, 16)
    u_off = edits_by_va[va_str]
    if patched_b[u_off] == 0xE8:
        target = u_va + 5 + struct.unpack_from("<i", patched_b, u_off + 1)[0]
        assert target == reg_va, (va_str, hex(target), hex(reg_va))
        seen_direct += 1
    else:
        assert unpatched_b[u_off : u_off + 4] == b"\x48\xc7\x40\x10", (
            va_str,
            unpatched_b[u_off : u_off + 8].hex(),
        )
        assert int.from_bytes(unpatched_b[u_off + 4 : u_off + 8], "little") > 0, va_str
        assert patched_b[u_off : u_off + 8] == b"\x48\xc7\x40\x10\x00\x00\x00\x00", (
            va_str,
            patched_b[u_off : u_off + 8].hex(),
        )
        ptr_edit = edits_list[edit_idx_by_va[va_str] + 1]
        ptr_va = int(ptr_edit["vaddr"], 16)
        ptr_off = int(ptr_edit["offset"], 16)
        ptr_len = len(ptr_edit["orig"]) // 2
        next_addrs = [v for v in sorted_ungated_addrs if v > u_va]
        if next_addrs:
            assert ptr_va < next_addrs[0], (va_str, ptr_edit)
        # Observed len->ptr gap in builtin.init is 0x37..0x50 bytes.
        assert 0 < ptr_va - u_va <= 0x60, (va_str, ptr_edit)
        assert ptr_va not in ungated_addrs, ptr_edit
        assert ptr_len >= 8, ptr_edit
        assert unpatched_b[ptr_off : ptr_off + ptr_len] != patched_b[ptr_off : ptr_off + ptr_len], (
            ptr_edit
        )
        assert unpatched_b[ptr_off : ptr_off + 2] in (b"\x48\x8d", b"\x4c\x8d"), (
            ptr_edit,
            unpatched_b[ptr_off : ptr_off + 4].hex(),
        )
        assert patched_b[ptr_off : ptr_off + 8] == b"\x48\xc7\x40\x08\x00\x00\x00\x00", ptr_edit
        seen_map += 1
assert seen_direct >= 1, (seen_direct, seen_map)
assert seen_map >= 1, (seen_direct, seen_map)

# internal_url_policy disables InternalURLPolicyDeniedHost, InternalURLPolicyHosts,
# InternalURLPolicyDenialInText, and ApplyInternalURLPolicy.
iup = m["discovered"]["internal_url_policy"]
assert m["config"]["internal_url_policy"] == "disable", m["config"]
for fn_key in ("denied_host_fn", "policy_hosts_fn", "denial_in_text_fn"):
    f_off = edits_by_va[iup[fn_key]]
    assert patched_b[f_off : f_off + 7] == b"\x31\xc0\x31\xdb\x31\xc9\xc3", fn_key
ab_off = edits_by_va[iup["apply_policy_branch"]]
assert patched_b[ab_off : ab_off + 5] == b"\x0f\x1f\x44\x00\x00", patched_b[
    ab_off : ab_off + 5
].hex()

# template_overrides routes TEMPLATE_DATA_DIR ahead of server model prompt sections and Mendel
# overrides (local-first).
to = m["discovered"]["template_overrides"]
assert m["config"]["template_overrides"] == "local-first", m["config"]
for hook_key in ("resolve_local_first_hook", "resolve_post_load_hook"):
    h_va = int(to[hook_key], 16)
    h_off = edits_by_va[to[hook_key]]
    assert patched_b[h_off] == 0xE9, hook_key
    target = h_va + 5 + struct.unpack_from("<i", patched_b, h_off + 1)[0]
    assert cave_lo <= target < cave_hi, (hook_key, hex(target))

# browser_local_network allows loopback/LAN URLs and guestPolicyProxy port-denylist dials.
bln = m["discovered"]["browser_local_network"]
assert m["config"]["browser_local_network"] == "allow", m["config"]
lnb_off = edits_by_va[bln["local_network_blocked_fn"]]
assert patched_b[lnb_off : lnb_off + 7] == b"\x31\xc0\x31\xdb\x31\xc9\xc3", (
    "local_network_blocked_fn"
)
for fn_key in ("local_port_denylist_check_url_fn", "local_port_denylist_check_addr_port_fn"):
    f_off = edits_by_va[bln[fn_key]]
    assert patched_b[f_off : f_off + 5] == b"\x31\xc0\x31\xdb\xc3", fn_key

# native_memory keeps upstream behavior (identity check across both sites).
nm = m["discovered"]["native_memory"]
assert m["config"]["native_memory"] == "upstream", m["config"]
for fn_key, nbytes in (
    ("native_memory_status_fn", 7),
    ("native_memory_available_fn", 3),
):
    nm_off = edits_by_va[nm[fn_key]]
    assert patched_b[nm_off : nm_off + nbytes] == unpatched_b[nm_off : nm_off + nbytes], fn_key

# config_ask keeps upstream behavior (identity checks across all 9 inlined SettingsModel sites).
ca = m["discovered"]["config_ask"]
assert m["config"]["config_ask"] == "upstream", m["config"]
assert len(ca["sites"]) == 9, ca["sites"]
edit_by_va = {e["vaddr"]: e for e in m["edits"]}
for site in ca["sites"]:
    for va_key in ("nil_fallback_vaddr", "call_vaddr"):
        edit = edit_by_va[site[va_key]]
        assert edit["orig"] == edit["new"], (site["func"], va_key, edit)
        off = int(edit["offset"], 16)
        nbytes = len(edit["orig"]) // 2
        assert patched_b[off : off + nbytes] == unpatched_b[off : off + nbytes], (
            site["func"],
            va_key,
        )

# remote_plugin_sync keeps upstream behavior (identity check on remotePluginSyncEnabled).
rps = m["discovered"]["remote_plugin_sync"]
assert m["config"]["remote_plugin_sync"] == "upstream", m["config"]
rps_off = edits_by_va[rps["remote_plugin_sync_enabled_fn"]]
assert patched_b[rps_off : rps_off + 3] == unpatched_b[rps_off : rps_off + 3], (
    "remote_plugin_sync_enabled_fn"
)

# gomaxprocs bypasses setUpGoMaxProcs 4-thread clamping.
gp = m["discovered"]["gomaxprocs"]
assert m["config"]["gomaxprocs"] == "uncapped", m["config"]
gp_off = edits_by_va[gp["setup_gomaxprocs_fn"]]
assert patched_b[gp_off : gp_off + 3] == b"\xc3\x90\x90", "setup_gomaxprocs_fn"
