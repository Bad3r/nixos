DRY=""
JOB=""
EXTRA=()
while [ $# -gt 0 ]; do
  case "$1" in
    -n|--dry-run)
      DRY="-n"; shift;;
    -j)
      shift;
      if [ $# -gt 0 ]; then
        JOB="$1"; shift;
      else
        echo "gh-actions-run: -j requires a job name" >&2; exit 2;
      fi;;
    -s|--secret|--secret-file)
      if [ $# -lt 2 ]; then
        echo "gh-actions-run: $1 requires a value" >&2; exit 2;
      fi
      EXTRA+=("$1" "$2"); shift 2;;
    --)
      shift; break;;
    -*)
      EXTRA+=("$1"); shift;;
    *)
      if [ -z "$JOB" ]; then JOB="$1"; shift; else EXTRA+=("$1"); shift; fi;;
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
exec act ${DRY} "${EXTRA[@]}" \
  -W .github/workflows \
  -P ubuntu-latest=ghcr.io/catthehacker/ubuntu:act-24.04 \
  push "$@"
