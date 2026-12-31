// wrapper-target.sh writes the texts of the patch, the wrappers and the probes to this file.
import input from "./wrapper-target.json" with { type: "json" };

const regexLiterals = input.patch.split("\n").flatMap((line) => {
	const match =
		line.match(/^\+\s+(\/.*\/[a-z]*)$/) ??
		line.match(/^\+\s+if \((\/.*\/[a-z]*)\.test\(/);
	return match ? [match[1]] : [];
});
const regexFromLiteral = (literal) => {
	const closingSlash = literal.lastIndexOf("/");
	return new RegExp(
		literal.slice(1, closingSlash),
		literal.slice(closingSlash + 1),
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
				found.length,
		);
	}
	return found[0];
};
const shebangPattern = pick("shebang", "bash|dash");
const targetPattern = pick("target", "target=");
const execPattern = pick("exec", "exec");
for (const [name, wrapper] of Object.entries(input.wrappers)) {
	if (!shebangPattern.test(wrapper.split("\n")[0])) {
		throw new Error(
			"claude-code " +
				name +
				" wrapper shebang is not classified as a shell launcher",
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
				matches.length,
		);
	}
	if (!matches[0].startsWith("/")) {
		throw new Error(
			"claude-code " + name + " wrapper target is not absolute: " + matches[0],
		);
	}
}
if (!shebangPattern.test(input.outer.split("\n")[0])) {
	throw new Error(
		"makeWrapper no longer emits a shebang classified as a shell launcher",
	);
}
const execMatch = input.outer.match(execPattern);
if (!execMatch) {
	throw new Error(
		"makeWrapper no longer emits the exec form consumed by shell-wrapper.patch",
	);
}
if (execMatch[2] !== input.outerTarget) {
	throw new Error(
		"makeWrapper exec target capture is " +
			execMatch[2] +
			", expected " +
			input.outerTarget,
	);
}
if (!shebangPattern.test(input.inner.split("\n")[0])) {
	throw new Error(
		"makeWrapper --inherit-argv0 no longer emits a shell-classified wrapper",
	);
}
const innerMatch = input.inner.match(execPattern);
if (!innerMatch || innerMatch[2] !== input.innerTarget) {
	throw new Error(
		"makeWrapper --inherit-argv0 exec form is not consumed by shell-wrapper.patch",
	);
}
const noArgMatch = input.noArgv0.match(execPattern);
if (!noArgMatch || noArgMatch[2] !== input.innerTarget) {
	throw new Error(
		"makeShellWrapper no-argv0 exec form is not consumed by shell-wrapper.patch",
	);
}
if (/\bexec\s+-a\b/.test(input.noArgv0)) {
	throw new Error("makeShellWrapper no-argv0 probe unexpectedly sets argv0");
}
if (execPattern.test(input.interpreter)) {
	throw new Error(
		"exec grammar resolves a generic makeWrapper interpreter wrapper",
	);
}
