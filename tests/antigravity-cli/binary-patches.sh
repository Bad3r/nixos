# shellcheck shell=bash
# modules/agents/antigravity-cli/checks.nix sets the paths of what this tests.
# shellcheck disable=SC2016,SC2154
set -euo pipefail
fail() {
	echo "FAIL: $*" >&2; exit 1
}
manifest=$patched/share/antigravity-cli/agy.patch.json
unpatched_elf=$unpatched/bin/.agy-wrapped
patched_elf=$patched/bin/.agy-wrapped
patched_overrides_elf=$patched_overrides/bin/.agy-wrapped
for elf in "$unpatched_elf" "$patched_elf" "$patched_overrides_elf"; do
	[ -x "$elf" ] || fail "missing executable ELF $elf"
done

[ "$(jq -r .discovery "$manifest")" = "dynamic" ] || fail "expected dynamic discovery"
[ "$(jq -r '.patches | join(",")' "$manifest")" = "$patch_sets" ] || fail "manifest patch sets"
[ "$(jq -r '.discovered.dev_mode.dev_mode_offset' "$manifest")" != "null" ] || fail "missing dev_mode_offset"
[ "$(jq -r '.discovered.dev_mode.ls_hook' "$manifest")" = "$(jq -r '.discovered.telemetry.ls_hook' "$manifest")" ] ||
	fail "dev_mode and telemetry ls_hook mismatch"
[ "$(jq -r .input_sha256 "$manifest")" = "$(sha256sum "$unpatched_elf" | cut -d' ' -f1)" ] ||
	fail "input checksum"
[ "$(jq -r .output_sha256 "$manifest")" = "$(sha256sum "$patched_elf" | cut -d' ' -f1)" ] ||
	fail "output checksum"
! grep -q "$unpatched" "$manifest" ||
	fail "manifest references the unpatched package"

# The binaries differ in exactly the bytes the manifest's edits change.
expected=$(jq '[.edits[] | . as $e | [range(0; $e.orig | length; 2) | select($e.orig[.:.+2] != $e.new[.:.+2])] | length] | add' "$manifest")
actual=$(cmp -l "$unpatched_elf" "$patched_elf" | wc -l || true)
[ "$actual" -eq "$expected" ] || fail "$actual bytes differ, manifest edits change $expected"

# static_prompts routes every listed pure-static PromptSection.Content through
# TemplateSource{}, hooks loadEmbeddedTemplate into the cave, and script_guard replaces CheckScriptGuard.
mkdir check check-overrides
ln -s "$manifest" check/manifest.json
ln -s "$unpatched_elf" check/unpatched
ln -s "$patched_elf" check/patched
(cd check && python3 -I "$binary_patches_test") || fail "binary patch manifest check"

# Explicit overrides for native_memory, config_ask, and remote_plugin_sync emit inline edits without a cave.
ln -s "$patched_overrides"/share/antigravity-cli/agy.patch.json check-overrides/manifest.json
ln -s "$unpatched_elf" check-overrides/unpatched
ln -s "$patched_overrides_elf" check-overrides/patched
(cd check-overrides && python3 -I "$binary_patch_overrides_test") || fail "override binary patch check"

# extract-templates exports embed.FS, static_section, proto_section, protocol_section,
# built-in agents, built-in assets, raw sections, and voice mixed-tape prompts.
"$gravityfalls" agy extract-templates "$unpatched_elf" "$TMPDIR/extracted" >"$TMPDIR/extract.json"
[ "$(jq -r .count "$TMPDIR/extract.json")" -eq 188 ] || fail "extract-templates count mismatch"
[ -s "$TMPDIR/extracted/system_prompts/Computer Use Instructions.tmpl" ] || fail "missing Computer Use Instructions.tmpl"
[ -s "$TMPDIR/extracted/system_prompts/MCP Connection Troubleshooting.tmpl" ] || fail "missing MCP Connection Troubleshooting.tmpl"
[ -s "$TMPDIR/extracted/extracted/browser_webview_identity.tmpl" ] || fail "missing browser_webview_identity.tmpl"
[ -s "$TMPDIR/extracted/extracted/image_generator_instructions.tmpl" ] || fail "missing image_generator_instructions.tmpl"
[ -s "$TMPDIR/extracted/extracted/audio_generator_instructions.tmpl" ] || fail "missing audio_generator_instructions.tmpl"
[ -s "$TMPDIR/extracted/extracted/plan_execute_protocol.plan.tmpl" ] || fail "missing plan_execute_protocol.plan.tmpl"
[ -s "$TMPDIR/extracted/builtin_agents/explorer.tmpl" ] || fail "missing builtin_agents/explorer.tmpl"
[ -s "$TMPDIR/extracted/builtin_assets/assets/shared/skills/memory/SKILL.md" ] || fail "missing memory/SKILL.md"
[ -s "$TMPDIR/extracted/builtin_assets/assets/shared/skills/native_swarm/SKILL.md" ] || fail "missing native_swarm/SKILL.md"
[ -s "$TMPDIR/extracted/builtin_assets/assets/shared/skills/native_swarm_coordination/SKILL.md" ] || fail "missing native_swarm_coordination/SKILL.md"
[ -s "$TMPDIR/extracted/builtin_assets/assets/shared/skills/native_swarm_sizing/SKILL.md" ] || fail "missing native_swarm_sizing/SKILL.md"
[ -s "$TMPDIR/extracted/raw_sections/model_overrides/MODEL_PLACEHOLDER_M525/guidelines.tmpl" ] || fail "missing MODEL_PLACEHOLDER_M525/guidelines.tmpl"
[ -s "$TMPDIR/extracted/raw_sections/model_overrides/base/work_efficiently.tmpl" ] || fail "missing base/work_efficiently.tmpl"
[ -s "$TMPDIR/extracted/voice/mixed_tape_prompts/voice/voice_system_instruction.tmpl" ] || fail "missing voice_system_instruction.tmpl"

# Every installed prompt must be reproducible from the editable checkout alone.
"$gravityfalls" agy render-templates "$templates_source" "$TMPDIR/from-checkout" >/dev/null
diff -qr "$TMPDIR/from-checkout" "$default_templates" || fail "installed templates differ from local render"

# Compare runtime names in both directions, including assets whose real extension is .md.
(cd "$TMPDIR/extracted" && find . -type f | sort) >"$TMPDIR/expected-names"
(cd "$default_templates" && find . -type f | sort) >"$TMPDIR/rendered-names"
diff -u "$TMPDIR/expected-names" "$TMPDIR/rendered-names" || fail "rendered template inventory"

# gravityfalls.lib.patchAgy defaults TEMPLATE_DATA_DIR to shipped templates and allows overrides.
grep -Fq 'if [ -z "${TEMPLATE_DATA_DIR:-}" ]; then' "$wrapped_default"/bin/agy ||
	fail "wrappedDefault missing TEMPLATE_DATA_DIR guard"
grep -Fq "export TEMPLATE_DATA_DIR='$shipped_templates'" "$wrapped_default"/bin/agy ||
	fail "wrappedDefault missing shipped default templates"
grep -Fq "$wrapped_default/libexec/agy-upstream" "$wrapped_default"/bin/agy ||
	fail "wrappedDefault missing agy-upstream exec target"
grep -Fq "export AGY_CLI_DISABLE_AUTO_UPDATE='true'" "$wrapped_default"/libexec/agy-upstream ||
	fail "wrappedDefault missing preserved AGY_CLI_DISABLE_AUTO_UPDATE"
grep -Fq "$wrapped_default/libexec/agy" "$wrapped_default"/libexec/agy-upstream ||
	fail "wrappedDefault agy-upstream missing patched ELF target"
grep -Fq 'if [ -z "${TEMPLATE_DATA_DIR:-}" ]; then' "$wrapped_custom"/bin/agy ||
	fail "wrappedCustom missing TEMPLATE_DATA_DIR guard"
grep -Fq "export TEMPLATE_DATA_DIR='$custom_templates'" "$wrapped_custom"/bin/agy ||
	fail "wrappedCustom missing customTemplates override"
grep -Fq "export AGY_CLI_DISABLE_AUTO_UPDATE='true'" "$wrapped_custom"/libexec/agy-upstream ||
	fail "wrappedCustom missing preserved AGY_CLI_DISABLE_AUTO_UPDATE"
grep -Fq "$wrapped_custom/libexec/agy" "$wrapped_custom"/libexec/agy-upstream ||
	fail "wrappedCustom agy-upstream missing patched ELF target"
printf 'custom\n' | cmp - "$custom_templates/builtin_agents/custom.tmpl" || fail "custom fragment render"
HOME="$TMPDIR" "$wrapped_default"/bin/agy --help 2>&1 | grep 'Usage of agy' || fail "wrappedDefault --help"

# Standalone dev_mode and telemetry subsets share ls_hook cleanly.
"$gravityfalls" agy patch "$unpatched_elf" "$TMPDIR/dev-mode-only" --patches dev_mode --dev-mode force-enable >/dev/null
[ "$(jq -r '.discovered | has("dev_mode") and (has("telemetry") | not)' "$TMPDIR/dev-mode-only.patch.json")" = "true" ] ||
	fail "standalone dev_mode manifest"
"$gravityfalls" agy patch "$unpatched_elf" "$TMPDIR/telemetry-only" --patches telemetry --telemetry force-disable >/dev/null
[ "$(jq -r '.discovered | has("telemetry") and (has("dev_mode") | not)' "$TMPDIR/telemetry-only.patch.json")" = "true" ] ||
	fail "standalone telemetry manifest"
rm -f "$TMPDIR/dev-mode-only" "$TMPDIR/dev-mode-only.patch.json" "$TMPDIR/telemetry-only" "$TMPDIR/telemetry-only.patch.json"

# Disabling map-registered/direct skills, hooks, agents, and sections succeeds without a cave.
"$gravityfalls" agy patch "$unpatched_elf" "$TMPDIR/disable-overrides" \
	--patches hooks,builtins \
	--disable-hooks content_filter_check \
	--disable-skills native_swarm,swarm \
	--disable-agents research,explorer \
	--disable-sections cli_overrides >/dev/null
[ "$(jq -r '(.discovered | has("cave") | not) and (.discovered.hooks.disabled_constructors | length == 1) and (.discovered.builtins.disabled_skill_calls | length == 2) and (.discovered.builtins.disabled_agent_sites | length >= 2) and (.discovered.builtins.disabled_section_sites | length == 1)' "$TMPDIR/disable-overrides.patch.json")" = "true" ] ||
	fail "hooks/builtins disable overrides manifest"
rm -f "$TMPDIR/disable-overrides" "$TMPDIR/disable-overrides.patch.json"

# Forcing native_swarm_variant succeeds without a cave (in-place stubs on rel_path + tool).
"$gravityfalls" agy patch "$unpatched_elf" "$TMPDIR/nsv-coord" \
	--patches builtins \
	--native-swarm-variant coordination >/dev/null
[ "$(jq -r '(.discovered | has("cave") | not) and (.config.builtins.native_swarm_variant == "coordination") and (.edits | length == 2) and ((.discovered.builtins.native_swarm_variants | map(.name) | sort) == ["coordination", "sizing"])' "$TMPDIR/nsv-coord.patch.json")" = "true" ] ||
	fail "native_swarm_variant coordination manifest"
rm -f "$TMPDIR/nsv-coord" "$TMPDIR/nsv-coord.patch.json"

# Static inspection succeeds cleanly on unpatched agy.
"$gravityfalls" agy inspect "$unpatched_elf" --json >"$TMPDIR/inspect.json"
[ "$(jq -r '(.discovery_probes.all_ok == true) and ((.embed_fs_tables | length) >= 9) and ((.embed_fs_tables | map(.entries | length) | add) >= 159) and (.registered_hooks | length >= 43) and (.registered_builtins | length >= 17)' "$TMPDIR/inspect.json")" = "true" ] ||
	fail "agy inspect check"
rm -f "$TMPDIR/inspect.json"

# Fail-closed negative checks: invalid ELF, mutated site, repatched binary, and unknown set all fail without writing output.
printf 'not-an-elf' >"$TMPDIR/bad-elf"
if "$gravityfalls" agy patch "$TMPDIR/bad-elf" "$TMPDIR/bad-out" 2>"$TMPDIR/bad.err"; then
	fail "patched a non-ELF input"
fi
[ ! -e "$TMPDIR/bad-out" ] || fail "wrote output for a non-ELF input"

cp "$unpatched_elf" "$TMPDIR/agy-mutated"
chmod u+w "$TMPDIR/agy-mutated"
gate_off=$(jq -r '.discovered.auto_update.update_gate as $v | .edits[] | select(.vaddr == $v) | .offset' "$manifest")
printf '\x00' | dd of="$TMPDIR/agy-mutated" bs=1 seek="$((gate_off))" conv=notrunc status=none
if "$gravityfalls" agy patch "$TMPDIR/agy-mutated" "$TMPDIR/mutated-out" --patches auto_update --auto-update force-disable 2>"$TMPDIR/mutated.err"; then
	fail "patched a mutated site"
fi
[ ! -e "$TMPDIR/mutated-out" ] || fail "wrote output for a mutated site"

if "$gravityfalls" agy patch "$patched_elf" "$TMPDIR/repatch-out" 2>"$TMPDIR/repatch.err"; then
	fail "re-patched an already patched binary"
fi
[ ! -e "$TMPDIR/repatch-out" ] || fail "wrote output on repatch"

if "$gravityfalls" agy patch "$unpatched_elf" "$TMPDIR/badset-out" --patches nonexistent 2>"$TMPDIR/badset.err"; then
	fail "accepted unknown patch set"
fi
grep -q 'unknown patch set' "$TMPDIR/badset.err" || fail "missing unknown patch set error message"
[ ! -e "$TMPDIR/badset-out" ] || fail "wrote output for unknown patch set"
rm -f "$TMPDIR/bad-elf" "$TMPDIR/agy-mutated"

# Preserved upstream wrapper with wrapTemplates = false keeps AGY_CLI_DISABLE_AUTO_UPDATE='true'
# and executes the patched ELF; the patched binary still starts.
grep -Fq "export AGY_CLI_DISABLE_AUTO_UPDATE='true'" "$patched"/bin/agy ||
	fail "patched missing preserved AGY_CLI_DISABLE_AUTO_UPDATE"
grep -Fq "$patched_elf" "$patched"/bin/agy ||
	fail "patched wrapper missing patched ELF target"
HOME="$TMPDIR" "$patched"/bin/agy --help 2>&1 | grep 'Usage of agy' || fail "agy --help"

# Offline print mode, signed out: the unpatched binary reaches the updater (which skips a
# read-only store directory) and fails to flush Clearcut telemetry at exit; the patched
# ELF does neither; wrappedDefault (autoUpdate = "upstream") keeps auto-update disabled
# via the preserved upstream wrapper. Each run lasts until its timeout, so they run
# side by side, each with its own home and log.
run_print() {
	mkdir -p "$TMPDIR/home-$2"
	HOME="$TMPDIR/home-$2" timeout 25 "$1" -p hi --log-file "$TMPDIR/$2.log" </dev/null >/dev/null 2>&1 || true
}
run_print "$unpatched_elf" unpatched &
run_print "$patched_elf" patched &
run_print "$wrapped_default"/bin/agy wrapped-default &
wait
grep -q -E 'Spawned background update process|is not fully accessible.*skipping update' "$TMPDIR/unpatched.log" ||
	fail "unpatched: updater not reached (test is blind)"
grep -q 'telemetry client' "$TMPDIR/unpatched.log" || fail "unpatched: no telemetry flush (test is blind)"
grep -q 'Auto-update disabled' "$TMPDIR/patched.log" || fail "patched: updater not disabled"
! grep -q -E 'Spawned background update process|is not fully accessible.*skipping update' "$TMPDIR/patched.log" ||
	fail "patched: updater reached"
! grep -q 'telemetry client' "$TMPDIR/patched.log" || fail "patched: telemetry client active"
! grep -q 'skipping empty or temp file' "$TMPDIR/patched.log" || fail "patched: file_watcher log line"
grep -q 'Auto-update disabled' "$TMPDIR/wrapped-default.log" || fail "wrappedDefault: updater not disabled"
! grep -q -E 'Spawned background update process|is not fully accessible.*skipping update' "$TMPDIR/wrapped-default.log" ||
	fail "wrappedDefault: updater reached"

echo "ok: agy binary patches ($expected bytes)" >"$out"
