# shellcheck shell=bash
DRY=""
JOB=""
EXTRA=()
while [ $# -gt 0 ]; do
	case "$1" in
	-n | --dry-run | --dryrun)
		DRY="-n"; shift
		;;
	-j | --job)
		if [ $# -lt 2 ]; then
			echo "gh-actions-run: $1 requires a job name" >&2; exit 2
		fi
		JOB="$2"; shift 2
		;;
	--job=*)
		JOB="${1#*=}"; shift
		;;
	--*=*)
		EXTRA+=("$1"); shift
		;;
	# The options of act that take the next word as their value.
	-[aCePsW] | --action-cache-path | --actor | --artifact-server-* | --cache-server-* | \
		--concurrent-jobs | --container-* | --defaultbranch | --directory | --env | \
		--env-file | --eventpath | --github-instance | --input | --input-file | \
		--local-repository | --matrix | --network | --platform | --remote-name | \
		--replace-ghe-action-* | --secret | --secret-file | --userns | --var | \
		--var-file | --workflows)
		if [ $# -lt 2 ]; then
			echo "gh-actions-run: $1 requires a value" >&2; exit 2
		fi
		EXTRA+=("$1" "$2"); shift 2
		;;
	--)
		shift; break
		;;
	-*)
		EXTRA+=("$1"); shift
		;;
	*)
		if [ -z "$JOB" ]; then
			JOB="$1"; shift
		else
			EXTRA+=("$1"); shift
		fi
		;;
	esac
done

if [ -z "${DRY}" ]; then
	if ! command -v docker >/dev/null 2>&1; then
		echo "docker not found. Enable the podman app, which provides it, or use: gh-actions-run --dry-run" >&2
		exit 1
	fi
fi

if [ ! -d .github/workflows ]; then
	echo "No workflows found at .github/workflows" >&2
	exit 1
fi

# Run all workflows for the push event; include defaults for robustness
if [ -n "$JOB" ]; then EXTRA=("-j" "$JOB" "${EXTRA[@]}"); fi
# The caller's options come last, because act takes the last value.
exec act ${DRY} \
	-W .github/workflows \
	-P ubuntu-latest=ghcr.io/catthehacker/ubuntu:act-24.04 \
	"${EXTRA[@]}" \
	push "$@"
