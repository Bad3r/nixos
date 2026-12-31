#!/usr/bin/env bash
set -euo pipefail
export LC_ALL=C

if ! publisher="$(command -v git-mirror-publish-python-docs)"; then
	printf '%s\n' 'run.sh: git-mirror-publish-python-docs is not on PATH' >&2
	exit 2
fi

tmpdir="$(mktemp -d)"
cleanup() {
	if [[ -d ${tmpdir} ]]; then
		chmod -R u+rwx "${tmpdir}" 2>/dev/null || true
		rm -r "${tmpdir}"
	fi
}
trap cleanup EXIT

repo="${tmpdir}/repo"
output="${tmpdir}/output"
mkdir -p "${repo}/Doc/library"
mkdir -p "${output}"
git -C "${repo}" init -q -b main
git -C "${repo}" config user.email publisher-test@example.invalid
git -C "${repo}" config user.name "Python docs publisher test"
: >"${repo}/Doc/conf.py"
: >"${repo}/Doc/contents.rst"
: >"${repo}/Doc/library/index.rst"
git -C "${repo}" add Doc
git -C "${repo}" commit -q -m 'add Python docs fixture'
git -C "${repo}" update-ref refs/remotes/origin/3.14 HEAD

: >"${output}/.test-root-stamp"

cd "${output}"
if PYTHON_DOCS_CURL_MODE=truncated "${publisher}" >stdout.log 2>stderr.log; then
	printf '%s\n' 'publisher accepted a truncated versions page' >&2
	exit 1
else
	publisher_status=$?
fi
if [[ ${publisher_status} -ne 18 ]]; then
	printf 'publisher returned %s after curl exited 18\n' "${publisher_status}" >&2
	cat stderr.log >&2
	exit 1
fi
if ! grep -Fq 'curl: (18) transfer closed with 4 bytes remaining' stderr.log; then
	printf '%s\n' 'curl failure was not reported' >&2
	cat stderr.log >&2
	exit 1
fi
cd "${tmpdir}"
if [[ -e output/current || -L output/current || -e output/current-branch || -d output/revisions ]]; then
	printf '%s\n' 'publisher created output from the partial versions page' >&2
	exit 1
fi

# A killed run leaves its unfinished revision behind.
mkdir -p "${output}/revisions/.tmp-3.14-killed.abcdef/Doc"

cd "${output}"
if PYTHON_DOCS_CURL_MODE=large "${publisher}" >stdout.log 2>stderr.log; then
	:
else
	publisher_status=$?
	printf 'publisher returned %s for a complete large page\n' "${publisher_status}" >&2
	cat stderr.log >&2
	exit 1
fi

cd "${tmpdir}"
sha="$(git -C "${repo}" rev-parse HEAD)"
expected_target="${output}/revisions/3.14-${sha}/Doc"
current_target="$(readlink -f output/current)"
if [[ ${current_target} != "${expected_target}" ]]; then
	printf 'expected current to resolve to %s, got %s\n' "${expected_target}" "${current_target}" >&2
	exit 1
fi
if [[ ! -f ${current_target}/conf.py || ! -f ${current_target}/contents.rst || ! -d ${current_target}/library ]]; then
	printf '%s\n' 'current does not point to complete Python documentation sources' >&2
	exit 1
fi
if [[ -e output/revisions/.tmp-3.14-killed.abcdef ]]; then
	printf '%s\n' 'publisher kept the unfinished revision of a killed run' >&2
	exit 1
fi
if [[ $(stat -c %a "${expected_target%/Doc}") != 755 ]]; then
	printf '%s\n' 'other users cannot read the published revision' >&2
	exit 1
fi
marker="$(cat output/current-branch)"
if [[ ${marker} != 3.14\ * ]]; then
	printf 'expected current-branch to start with 3.14, got %s\n' "${marker}" >&2
	exit 1
fi

# Publishing a new commit when existing revisions have newer mtimes (e.g. a
# backward clock step) must never prune the active published revision.
printf '# updated\n' >"${repo}/Doc/conf.py"
git -C "${repo}" add Doc/conf.py
git -C "${repo}" commit -q -m 'update Python docs fixture'
git -C "${repo}" update-ref refs/remotes/origin/3.14 HEAD
new_sha="$(git -C "${repo}" rev-parse HEAD)"

for old_name in "3.14-${sha}" "3.14-old1" "3.14-old2"; do
	mkdir -p "${output}/revisions/${old_name}/Doc/library"
	: >"${output}/revisions/${old_name}/Doc/conf.py"
	: >"${output}/revisions/${old_name}/Doc/contents.rst"
	touch -d '+1 hour' "${output}/revisions/${old_name}"
done

cd "${output}"
if PYTHON_DOCS_CURL_MODE=large "${publisher}" >stdout.log 2>stderr.log; then
	:
else
	publisher_status=$?
	printf 'publisher returned %s when pruning future-dated revisions\n' "${publisher_status}" >&2
	cat stderr.log >&2
	exit 1
fi

cd "${tmpdir}"
expected_target="${output}/revisions/3.14-${new_sha}/Doc"
current_target="$(readlink -f output/current || true)"
if [[ ${current_target} != "${expected_target}" || ! -f ${current_target}/conf.py ]]; then
	printf 'expected active current %s with conf.py to survive pruning, got %s\n' "${expected_target}" "${current_target}" >&2
	exit 1
fi
rev_count="$(find "${output}/revisions" -mindepth 1 -maxdepth 1 -type d | wc -l)"
if [[ ${rev_count} -ne 3 ]]; then
	printf 'expected 3 revisions after publish prune, got %s\n' "${rev_count}" >&2
	exit 1
fi

# Already-current fast path must also preserve the active revision, and open
# one that an older version published for its owner only.
chmod 0700 "${output}/revisions/3.14-${new_sha}"
mkdir -p "${output}/revisions/3.14-old3/Doc/library"
: >"${output}/revisions/3.14-old3/Doc/conf.py"
: >"${output}/revisions/3.14-old3/Doc/contents.rst"
touch -d '+2 hour' "${output}/revisions/3.14-old3"

cd "${output}"
if PYTHON_DOCS_CURL_MODE=large "${publisher}" >stdout.log 2>stderr.log; then
	:
else
	publisher_status=$?
	printf 'publisher returned %s on already-current prune\n' "${publisher_status}" >&2
	cat stderr.log >&2
	exit 1
fi

cd "${tmpdir}"
current_target="$(readlink -f output/current || true)"
if [[ ${current_target} != "${expected_target}" || ! -f ${current_target}/conf.py ]]; then
	printf 'expected active current %s with conf.py to survive already-current pruning, got %s\n' "${expected_target}" "${current_target}" >&2
	exit 1
fi
rev_count="$(find "${output}/revisions" -mindepth 1 -maxdepth 1 -type d | wc -l)"
if [[ ${rev_count} -ne 3 ]]; then
	printf 'expected 3 revisions after already-current prune, got %s\n' "${rev_count}" >&2
	exit 1
fi

if [[ $(stat -c %a "${expected_target%/Doc}") != 755 ]]; then
	printf '%s\n' 'an already current revision stayed private' >&2
	exit 1
fi

# An unreadable revisions directory must fail pruning instead of exiting 0.
if [[ "$(id -u)" -ne 0 ]]; then
	chmod 0300 "${output}/revisions"
	cd "${output}"
	if PYTHON_DOCS_CURL_MODE=large "${publisher}" >stdout.log 2>stderr.log; then
		chmod 0700 "${output}/revisions"
		printf '%s\n' 'publisher exited 0 when revisions directory was unreadable' >&2
		exit 1
	else
		publisher_status=$?
	fi
	chmod 0700 "${output}/revisions"
	if [[ ${publisher_status} -ne 1 ]]; then
		printf 'publisher returned %s when revisions directory was unreadable\n' "${publisher_status}" >&2
		cat stderr.log >&2
		exit 1
	fi
	if ! grep -Fq 'Permission denied' stderr.log; then
		printf '%s\n' 'find permission error was not reported' >&2
		cat stderr.log >&2
		exit 1
	fi
	cd "${tmpdir}"
fi

printf '%s\n' 'ok: curl failures propagate and large buffered pages publish successfully'
