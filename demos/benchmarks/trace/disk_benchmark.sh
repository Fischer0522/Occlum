#!/bin/bash
set -e

GREEN='\033[1;32m'
YELLOW='\033[1;33m'
RED='\033[1;31m'
NC='\033[0m'

SCRIPT_DIR=$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )
BOMFILE=${SCRIPT_DIR}/trace.yaml
OUTPUT_DIR="${SCRIPT_DIR}/benchmark_results"

# Disk types to test
DISK_TYPES=("sefs" "sworndisk" "cryptdisk")

# Disk paths for each disk type (inside Occlum)
declare -A DISK_PATHS
DISK_PATHS["sefs"]="/root/diskfile"
DISK_PATHS["sworndisk"]="/dev/sworndisk"
DISK_PATHS["cryptdisk"]="/dev/cryptdisk"

# Default trace file
TRACE_FILE="hm_0"

function usage() {
    echo "Usage: $0 [trace_file]"
    echo "  trace_file: trace file name without .csv extension (default: hm_0)"
    echo "  Available traces in msr-test/: hm_0, hm_1, mds_0, prn_0, prn_1, proj_0, etc."
    exit 1
}

function compile_trace() {
    echo -e "${YELLOW}Compiling trace program...${NC}" >&2
    cd "${SCRIPT_DIR}"
    g++ trace.cpp -std=c++11 -o trace
}

function init_occlum_instance() {
    local disk_type=$1
    echo -e "${YELLOW}Initializing Occlum instance for ${disk_type}...${NC}" >&2

    cd "${SCRIPT_DIR}"
    rm -rf occlum_instance && occlum new occlum_instance >&2
    cd occlum_instance

    TCS_NUM=$(($(nproc) * 2))

    if [ "$disk_type" == "sefs" ]; then
        # SEFS: no ext2 mount needed
        new_json="$(jq --argjson THREAD_NUM ${TCS_NUM} '
            .resource_limits.user_space_size="5000MB" |
            .resource_limits.user_space_max_size = "5000MB" |
            .resource_limits.kernel_space_heap_size = "5000MB" |
            .resource_limits.kernel_space_heap_max_size="5000MB" |
            .resource_limits.max_num_of_threads = $THREAD_NUM' Occlum.json)"
    else
        # SwornDisk or CryptDisk: mount ext2
        new_json="$(jq --argjson THREAD_NUM ${TCS_NUM} --arg DISK_NAME "$disk_type" '
            .resource_limits.user_space_size="5000MB" |
            .resource_limits.user_space_max_size = "5000MB" |
            .resource_limits.kernel_space_heap_size = "5000MB" |
            .resource_limits.kernel_space_heap_max_size="5000MB" |
            .resource_limits.max_num_of_threads = $THREAD_NUM |
            .mount += [{"target": "/ext2", "type": "ext2", "options": {"disk_size": "50GB", "disk_name": $DISK_NAME}}]' Occlum.json)"
    fi

    echo "${new_json}" > Occlum.json

    rm -rf image
    copy_bom -f "$BOMFILE" --root image --include-dir /opt/occlum/etc/template >&2
    occlum build >&2

    cd "${SCRIPT_DIR}"
}

function run_trace_test() {
    local disk_type=$1
    local trace_file=$2
    local output_file="${OUTPUT_DIR}/${trace_file}_${disk_type}_output.txt"
    local disk_path=${DISK_PATHS[$disk_type]}

    echo -e "${GREEN}Running trace [${trace_file}] on ${disk_type}...${NC}" >&2

    cd "${SCRIPT_DIR}/occlum_instance"
    occlum run /bin/trace "${disk_path}" "/msr-test/${trace_file}.csv" 2>&1 | tee "${output_file}" >&2
    cd "${SCRIPT_DIR}"
}

function parse_results() {
    local trace_file=$1
    local disk_type=$2
    local output_file="${OUTPUT_DIR}/${trace_file}_${disk_type}_output.txt"

    # Parse output:
    # Total Read size: 11252.8 MiB, Total Write size: 23406.5 MiB
    # Total latency: 194.492 seconds
    # Bandwidth: 178.204MiB/s

    # "Total Read size: 11252.8 MiB, Total Write size: 23406.5 MiB"
    # Fields: $1=Total $2=Read $3=size: $4=11252.8 $5=MiB, $6=Total $7=Write $8=size: $9=23406.5 $10=MiB
    local read_size=$(grep "Total Read size:" "${output_file}" 2>/dev/null | awk '{print $4}')
    local write_size=$(grep "Total Write size:" "${output_file}" 2>/dev/null | awk '{print $9}')
    local total_latency=$(grep "Total latency:" "${output_file}" 2>/dev/null | awk '{print $3}')
    local bandwidth=$(grep "^Bandwidth:" "${output_file}" 2>/dev/null | awk '{print $2}' | sed 's/MiB\/s//')
    local read_cost=$(grep "^read cost:" "${output_file}" 2>/dev/null | awk '{print $3}')
    local write_cost=$(grep "^write cost:" "${output_file}" 2>/dev/null | awk '{print $3}')
    local fsync_cost=$(grep "fsync+close cost:" "${output_file}" 2>/dev/null | awk '{print $3}')

    echo "{\"trace\":\"${trace_file}\",\"disk_type\":\"${disk_type}\",\"read_size_mb\":${read_size:-0},\"write_size_mb\":${write_size:-0},\"read_cost_s\":${read_cost:-0},\"write_cost_s\":${write_cost:-0},\"total_latency_s\":${total_latency:-0},\"fsync_cost_s\":${fsync_cost:-0},\"bandwidth_mb_s\":${bandwidth:-0}}"
}

function run_benchmark() {
    local trace_file=$1
    local results=()

    for disk_type in "${DISK_TYPES[@]}"; do
        echo -e "\n${YELLOW}========== Testing ${trace_file} on ${disk_type} ==========${NC}\n" >&2

        init_occlum_instance "$disk_type"
        run_trace_test "$disk_type" "$trace_file"
        results+=("$(parse_results "$trace_file" "$disk_type")")
    done

    # Return results (only JSON lines)
    printf '%s\n' "${results[@]}"
}

# Main
mkdir -p "${OUTPUT_DIR}"

if [ "$1" == "-h" ] || [ "$1" == "--help" ]; then
    usage
fi

if [ -n "$1" ]; then
    TRACE_FILE=$1
fi

compile_trace

# Set result JSON filename with trace name
RESULT_JSON="${OUTPUT_DIR}/${TRACE_FILE}_benchmark_result.json"

echo -e "${YELLOW}Starting trace benchmark with trace file: ${TRACE_FILE}${NC}" >&2

all_results=$(run_benchmark "$TRACE_FILE")

# Generate JSON output
echo "[" > "${RESULT_JSON}"
echo "$all_results" | sed 's/$/,/' | sed '$ s/,$//' >> "${RESULT_JSON}"
echo "]" >> "${RESULT_JSON}"

echo -e "\n${GREEN}========== Benchmark Complete ==========${NC}" >&2
echo -e "${GREEN}Results saved to: ${RESULT_JSON}${NC}" >&2
cat "${RESULT_JSON}"

