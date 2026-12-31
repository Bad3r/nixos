import { readFileSync } from "node:fs";

const patch = readFileSync(process.env.PATCH_FILE, "utf8");
const wrapperPaths = JSON.parse(process.env.WRAPPER_PATHS);
const regexLiterals = patch
  .split("\n")
  .flatMap((line) => {
    const match =
      line.match(/^\+\s+(\/.*\/[a-z]*)$/) ??
      line.match(/^\+\s+if \((\/.*\/[a-z]*)\.test\(/);
    return match ? [match[1]] : [];
  });
const regexFromLiteral = (literal) => {
  const closingSlash = literal.lastIndexOf("/");
  return new RegExp(
    literal.slice(1, closingSlash),
    literal.slice(closingSlash + 1)
  );
};
const regexes = regexLiterals.map(regexFromLiteral);
const pick = (label, needle) => {
  const found = regexes.filter((regex) => regex.source.includes(needle));
  if (found.length !== 1) {
    throw new Error(
      "shell-wrapper.patch must expose exactly one " +
        label +
        " regex, found " +
        found.length
    );
  }
  return found[0];
};
const shebangPattern = pick("shebang", "bash|dash");
const targetPattern = pick("target", "target=");
const execPattern = pick("exec", "exec");
for (const [name, path] of Object.entries(wrapperPaths)) {
  const wrapper = readFileSync(path, "utf8");
  if (!shebangPattern.test(wrapper.split("\n")[0])) {
    throw new Error(
      "claude-code " +
        name +
        " wrapper shebang is not classified as a shell launcher"
    );
  }
  const matches = wrapper.split("\n").flatMap((line) => {
    const match = line.match(targetPattern);
    return match ? [match[1] ?? match[2] ?? match[3]] : [];
  });
  if (matches.length !== 1) {
    throw new Error(
      "claude-code " +
        name +
        " wrapper must have exactly one target assignment, found " +
        matches.length
    );
  }
  if (!matches[0].startsWith("/")) {
    throw new Error(
      "claude-code " + name + " wrapper target is not absolute: " + matches[0]
    );
  }
}
const probe = readFileSync(process.env.PROBE_FILE, "utf8");
if (!shebangPattern.test(probe.split("\n")[0])) {
  throw new Error(
      "makeWrapper no longer emits a shebang classified as a shell launcher"
  );
}
const execMatch = probe.match(execPattern);
if (!execMatch) {
  throw new Error(
    "makeWrapper no longer emits the exec form consumed by shell-wrapper.patch"
  );
}
if (execMatch[2] !== process.env.PROBE_WRAPPED) {
  throw new Error(
    "makeWrapper exec target capture is " +
      execMatch[2] +
      ", expected " +
      process.env.PROBE_WRAPPED
  );
}
const innerProbe = readFileSync(process.env.PROBE_INNER, "utf8");
if (!shebangPattern.test(innerProbe.split("\n")[0])) {
  throw new Error(
    "makeWrapper --inherit-argv0 no longer emits a shell-classified wrapper"
  );
}
const innerMatch = innerProbe.match(execPattern);
if (!innerMatch || innerMatch[2] !== process.env.PROBE_TARGET) {
  throw new Error(
    "makeWrapper --inherit-argv0 exec form is not consumed by shell-wrapper.patch"
  );
}
const noArgProbe = readFileSync(process.env.PROBE_NO_ARG, "utf8");
const noArgMatch = noArgProbe.match(execPattern);
if (!noArgMatch || noArgMatch[2] !== process.env.PROBE_TARGET) {
  throw new Error(
    "makeShellWrapper no-argv0 exec form is not consumed by shell-wrapper.patch"
  );
}
if (/\bexec\s+-a\b/.test(noArgProbe)) {
  throw new Error("makeShellWrapper no-argv0 probe unexpectedly sets argv0");
}
const interpreterProbe = readFileSync(process.env.PROBE_INTERPRETER, "utf8");
if (execPattern.test(interpreterProbe)) {
  throw new Error(
    "exec grammar resolves a generic makeWrapper interpreter wrapper"
  );
}
