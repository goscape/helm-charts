#!/usr/bin/env bash
# snapshots.sh [--update]: does the chart still write what it wrote?
#
# tests/values has sets of values, and tests/snapshots what the chart makes of each. A
# change of a template shows there, in the change that is looked at, and one that nobody
# meant fails here. Each set names its images, so that new ones change nothing. Helm 4
# ends each file with an empty line and Helm 3 does not: those are left out.
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
for values in tests/values/*.yaml; do
	# What changes with every release, or follows from the rest of the file.
	helm template goscape-test charts/goscape --namespace game -f "$values" |
		sed -E 's#(helm.sh/chart: goscape)-.*#\1-VERSION#; s#(checksum/[a-z]+:) .*#\1 HASH#; s#(image: busybox):.*#\1:VERSION#' |
		awk '/^$/ {empty++; next} !/^---$/ {while (empty-- > 0) print ""} {empty = 0; print}' \
			>"$work/$(basename "$values")"
done
if [ "${1:-}" = --update ]; then
	mkdir -p tests/snapshots
	find tests/snapshots -name '*.yaml' -delete
	cp "$work"/*.yaml tests/snapshots/
	echo "written: $(find "$work" -name '*.yaml' | wc -l) snapshots"
elif ! diff -ru tests/snapshots "$work"; then
	echo "The chart writes something else than it did. If that is meant, run: make snapshots" >&2
	exit 1
else
	echo "ok: $(find "$work" -name '*.yaml' | wc -l) snapshots"
fi
