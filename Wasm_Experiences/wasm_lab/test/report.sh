#!/usr/bin/env bash
# A script that speeds up the viewing of the main functions in the run.pl file.

# ----------------------------------------------------------------------- Check

set -euo pipefail

# Execute as a resource, not directly.
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    echo "[ERROR] : '${BASH_SOURCE[0]}' must be sourced, not executed directly!" >&2
    exit 1
fi

# Not allowed to execute as root.
if [[ $EUID -eq 0 ]]; then
    echo "[ERROR] : This script cannot be used in root mode!" >&2
    exit 1
fi

# The name of the experiment should not be the path.
experiment_dir="${1:-}"
experiment_dir="${experiment_dir%/}"
if [[ ! "$experiment_dir" =~ ^[a-zA-Z0-9_-]+$ ]]; then
    echo "[ERROR] : Invalid experiment name!" >&2
    exit 1
fi

# The run.pl script must be present.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT_PERL="$SCRIPT_DIR/../run.pl"
if [[ ! -f "$SCRIPT_PERL" ]]; then
    echo "[ERROR] : Script 'run.pl' not found!" >&2
    exit 1
fi

# ----------------------------------------------------------------------- Report

# Output
report_dir="$SCRIPT_DIR/results"
mkdir -p "$report_dir"

today=$(date "+%Y-%m-%d")
now=$(date "+%Y-%m-%d %H:%M:%S")
report_path="${report_dir}/${experiment_dir}_${today}.txt"

if [[ -e "$report_path" ]]; then
    base_path="${report_path%.txt}"
    counter=1

    while [[ -e "${base_path}_${counter}.txt" ]]; do
        ((counter++))
    done

    report_path="${base_path}_${counter}.txt"
fi

LINE=$(printf -- '-%.0s' {1..80})

# Generate report
{
    echo "$experiment_dir : $now"
    echo ""
    echo "$ perl run.pl build $experiment_dir"
    perl "$SCRIPT_PERL" build "$experiment_dir"
    echo "$LINE"
    echo "$ perl run.pl compare $experiment_dir"
    perl "$SCRIPT_PERL" compare "$experiment_dir"
    echo "$LINE"
    echo "$ perl run.pl run $experiment_dir"
    perl "$SCRIPT_PERL" run "$experiment_dir"
    echo "$LINE"
} 2>&1 | tee "$report_path"

echo ""
echo "[DONE] : Report saved at '$report_path'"
