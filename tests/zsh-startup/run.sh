# shellcheck shell=bash
# modules/shell/zsh/checks.nix sets the variables of the first lines: the test home and the zsh configuration.
# shellcheck disable=SC2016,SC2154
for file in "$files/.zshenv" "$files/.config/zsh/.zshenv" "$files/.config/zsh/.zshrc"; do
	zsh -n "$file"
done
for name in "${site_functions[@]}"; do
	zsh -n "$profile/share/zsh/site-functions/$name"
done

# The path is fixed at eval time. Outside the sandbox's private /tmp, a leftover or
# planted directory makes mkdir fail instead of being reused or written through.
if ! mkdir -m 700 -- "$home_dir" 2>/dev/null; then
	echo "shell/zsh-startup: $home_dir already exists; this check needs the sandbox's private /tmp" >&2
	exit 1
fi
trap 'rm -rf -- "$home_dir"' EXIT
cp -rs "$files"/. "$home_dir"/
chmod -R u+w "$home_dir"
HOME="$home_dir" NIX_PROFILES="$profile" TERM=xterm-256color \
	zsh -i -c exit 2>startup.log
if [ -s startup.log ]; then
	cat startup.log >&2
	exit 1
fi

# cp shows progress in a terminal and is the plain cp everywhere else.
cp_is() { HOME="$home_dir" NIX_PROFILES="$profile" TERM=xterm-256color "$@"; }
cp_is script -qec 'zsh -i -c "functions cp; alias cp"' /dev/null \
	</dev/null >cp-terminal.log
grep -q 'bin/cp-progress "$@"' cp-terminal.log
grep -q "cp='cp -a'" cp-terminal.log
cp_is zsh -i -c 'functions cp || alias cp' >cp-plain.log
[ "$(cat cp-plain.log)" = "cp='cp -a'" ]

# The GitHub token goes to Nix's netrc file and never into the environment.
netrc=$netrc_file
mkdir -m 700 "$home_dir"/run "$home_dir"/bin
printf '%s\n' '#!/bin/sh' '[ -z "$GH_TOKEN" ] || exit 9' "cat $home_dir/token" \
	>"$home_dir"/bin/gh
chmod +x "$home_dir"/bin/gh
start_shell() {
	HOME="$home_dir" NIX_PROFILES="$profile" TERM=xterm-256color GH_TOKEN=project-token \
		PATH="$home_dir/bin:$PATH" zsh -i -c 'env; typeset' >shell-state.log
	if grep -E 'dummy-(one|two)' shell-state.log; then
		echo "shell/zsh-startup: the shell state holds the GitHub token" >&2
		exit 1
	fi
}
wait_for() {
	for _ in $(seq 100); do
		if "$@"; then return 0; fi
		sleep 0.1
	done
	echo "shell/zsh-startup: timed out waiting for: $*" >&2
	exit 1
}
netrc_gone() { [ ! -e "$netrc" ]; }

echo dummy-one >"$home_dir"/token
start_shell
[ "$(stat -c %a "$netrc")" = 600 ]
[ "$(grep -c 'login x-access-token password dummy-one$' "$netrc")" = 2 ]
echo dummy-two >"$home_dir"/token
start_shell
wait_for grep -q 'password dummy-two$' "$netrc"
[ "$(stat -c %a "$netrc")" = 600 ]
# A locked keyring: no token, but gh still lists the account.
mkdir -p "$home_dir"/.config/gh
echo 'github.com:' >"$home_dir"/.config/gh/hosts.yml
rm "$home_dir"/token
start_shell
sleep 1
grep -q 'password dummy-two$' "$netrc"
# Logged out of gh.
echo '{}' >"$home_dir"/.config/gh/hosts.yml
start_shell
wait_for netrc_gone

mkdir -p "$home_dir"/mktmpdir-parent/child
ln -s mktmpdir-parent/child "$home_dir"/mktmpdir-link
mktmpdir_out=$(HOME="$home_dir" NIX_PROFILES="$profile" zsh <<'ZEOF'
set -eu
fpath=("$NIX_PROFILES/share/zsh/site-functions" $fpath)
autoload -Uz mktmpdir
cd -- "$HOME"
mktmpdir mktmpdir-link/..
ZEOF
)
created_dir=$(printf '%s\n' "$mktmpdir_out" | sed -n 's/^\[i\] //p')
[[ "$created_dir" == "$home_dir"/mktmpdir-parent/* ]]
[[ ! -e "$created_dir" ]]
[[ "$(ls -A "$home_dir"/mktmpdir-parent)" == child ]]

HOME="$home_dir" NIX_PROFILES="$profile" LC_ALL=C.UTF-8 zsh "$url_functions"

touch "$out"
