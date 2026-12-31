# shellcheck shell=bash
# jupyter-all.nix sets package.
# shellcheck disable=SC2154

wrapperData=$("$package/bin/jupyter" --paths --json | jq -r '.data[0]')

# jupyter_path() lists JUPYTER_PATH ahead of sys.prefix, so data[0]
# landing on the environment itself means the injected entry is gone
# and the copy below would take ipykernel's kernels directory instead.
if [ "$wrapperData" = "$package/share/jupyter" ]; then
	echo "jupyter --paths resolved data[0] to the environment ($wrapperData), not the wrapper kernel dir" >&2
	exit 1
fi

install -d "$out/share/jupyter"
cp -R "$wrapperData/kernels" "$out/share/jupyter/kernels"
chmod -R u+w "$out/share/jupyter/kernels"
rm -rf "$out/share/jupyter/kernels/python3"

if [ -z "$(ls -A "$out/share/jupyter/kernels")" ]; then
	echo "no kernelspecs left to export from $wrapperData" >&2
	exit 1
fi

for spec in "$out"/share/jupyter/kernels/*/kernel.json; do
	argv0=$(jq -r '.argv[0]' "$spec")
	case "$argv0" in
	"$NIX_STORE"/*) ;;
	*)
		echo "$spec has argv[0] '$argv0', not a store path: it would resolve through PATH outside the wrapper" >&2
		exit 1
		;;
	esac
done
