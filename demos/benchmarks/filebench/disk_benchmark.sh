#!/bin/bash
set -e

GREEN='\033[1;32m'
YELLOW='\033[1;33m'
RED='\033[1;31m'
NC='\033[0m'

SCRIPT_DIR=$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )
BOMFILE=${SCRIPT_DIR}/filebench.yaml
OUTPUT_DIR="${SCRIPT_DIR}/benchmark_results"

# Workloads to test
WORKLOADS=("fileserver" "oltp" "varmail" "videoserver")

# Disk types to test
DISK_TYPES=("sefs" "sworndisk" "cryptdisk")

# Test directory paths for each disk type
declare -A TEST_DIRS
TEST_DIRS["sefs"]="/root/fbtest"
TEST_DIRS["sworndisk"]="/ext2/fbtest"
TEST_DIRS["cryptdisk"]="/ext2/fbtest"

function usage() {
    echo "Usage: $0 [workload]"
    echo "  workload: fileserver | oltp | varmail | videoserver | all (default: all)"
    exit 1
}

function check_filebench() {
    if [ ! -e ${SCRIPT_DIR}/filebench/filebench ]; then
        echo "Error: filebench not found. Building filebench first..."
        ./dl_and_build_filebench.sh
    fi
}

function generate_workload_file() {
    local workload=$1
    local disk_type=$2
    local test_dir=${TEST_DIRS[$disk_type]}
    local template_file="${SCRIPT_DIR}/workloads/${workload}-template.f"
    local output_file="${SCRIPT_DIR}/workloads/${workload}-${disk_type}.f"

    if [ ! -e "${template_file}" ]; then
        echo -e "${RED}Template not found: ${template_file}${NC}"
        return 1
    fi

    # Replace placeholder with actual directory
    # Use single quotes to prevent bash from expanding $BENCHMARK_DIR as a variable
    sed 's|\$BENCHMARK_DIR\$|'"${test_dir}"'|g' "${template_file}" > "${output_file}"

    echo "${workload}-${disk_type}.f"
}

function init_occlum_instance() {
    local disk_type=$1
    echo -e "${YELLOW}Initializing Occlum instance for ${disk_type}...${NC}" >&2

    rm -rf occlum_instance && occlum new occlum_instance
    cd occlum_instance

    TCS_NUM=$(($(nproc) * 2))

    if [ "$disk_type" == "sefs" ]; then
        # SEFS: no ext2 mount needed
        new_json="$(jq --argjson THREAD_NUM ${TCS_NUM} '
            .resource_limits.user_space_size="10000MB" |
            .resource_limits.user_space_max_size = "10000MB" |
            .resource_limits.kernel_space_heap_size = "5000MB" |
            .resource_limits.kernel_space_heap_max_size="5000MB" |
            .resource_limits.max_num_of_threads = $THREAD_NUM' Occlum.json)"
    else
        # SwornDisk or CryptDisk: mount ext2
        new_json="$(jq --argjson THREAD_NUM ${TCS_NUM} --arg DISK_NAME "$disk_type" '
            .resource_limits.user_space_size="10000MB" |
            .resource_limits.user_space_max_size = "10000MB" |
            .resource_limits.kernel_space_heap_size = "5000MB" |
            .resource_limits.kernel_space_heap_max_size="5000MB" |
            .resource_limits.max_num_of_threads = $THREAD_NUM |
            .mount += [{"target": "/ext2", "type": "ext2", "options": {"disk_size": "50GB", "disk_name": $DISK_NAME}}]' Occlum.json)"
    fi
    echo "${new_json}" > Occlum.json

    rm -rf image
    copy_bom -f $BOMFILE --root image --include-dir /opt/occlum/etc/template
    occlum build
    cd ..
}

function run_filebench_test() {
    local disk_type=$1
    local workload=$2
    local workload_file=$3
    local output_file="${OUTPUT_DIR}/${workload}_${disk_type}_output.txt"

    echo -e "${GREEN}Running filebench [${workload}] on ${disk_type}...${NC}" >&2

    cd occlum_instance
    occlum run /bin/filebench -f "/workloads/${workload_file}" 2>&1 | tee "${output_file}" >&2
    cd ..
}

function parse_results() {
    local workload=$1
    local disk_type=$2
    local output_file="${OUTPUT_DIR}/${workload}_${disk_type}_output.txt"

    # Parse IO Summary line:
    # 62.621: IO Summary: 538933 ops 8981.305 ops/s 816/1633 rd/wr 217.3mb/s   6.0ms/op
    local summary=$(grep "IO Summary:" "${output_file}" 2>/dev/null | tail -1)

    if [ -z "$summary" ]; then
        echo "{\"workload\":\"${workload}\",\"disk_type\":\"${disk_type}\",\"error\":\"no summary found\"}"
        return
    fi

    # Fields: $1=timestamp, $2=IO, $3=Summary:, $4=ops, $5=ops, $6=ops_per_sec, $7=ops/s, $8=rd/wr_ratio, $9=rd/wr, $10=throughput, $11=latency
    local ops=$(echo "$summary" | awk '{print $4}')
    local ops_per_sec=$(echo "$summary" | awk '{print $6}')
    local rd_wr=$(echo "$summary" | awk '{print $8}')
    local rd_ops=$(echo "$rd_wr" | cut -d'/' -f1)
    local wr_ops=$(echo "$rd_wr" | cut -d'/' -f2)
    local throughput=$(echo "$summary" | awk '{print $10}' | sed 's/mb\/s//i')
    local latency=$(echo "$summary" | awk '{print $11}' | sed 's/ms\/op//i')

    echo "{\"workload\":\"${workload}\",\"disk_type\":\"${disk_type}\",\"total_ops\":${ops:-0},\"ops_per_sec\":${ops_per_sec:-0},\"read_ops\":${rd_ops:-0},\"write_ops\":${wr_ops:-0},\"throughput_mb_s\":${throughput:-0},\"latency_ms\":${latency:-0}}"
}

function run_single_workload() {
    local workload=$1
    local results=()

    for disk_type in "${DISK_TYPES[@]}"; do
        echo -e "\n${YELLOW}========== Testing ${workload} on ${disk_type} ==========${NC}\n" >&2

        # Generate workload file with correct path
        local workload_file=$(generate_workload_file "$workload" "$disk_type" 2>/dev/null)
        if [ $? -ne 0 ]; then
            continue
        fi

        init_occlum_instance "$disk_type" >&2
        run_filebench_test "$disk_type" "$workload" "$workload_file"
        results+=("$(parse_results $workload $disk_type)")
    done

    # Return results (only JSON lines)
    printf '%s\n' "${results[@]}"
}

function main() {
    local selected_workload="${1:-all}"

    mkdir -p "${OUTPUT_DIR}"
    check_filebench

    # Set result JSON filename with workload name
    local RESULT_JSON="${OUTPUT_DIR}/${selected_workload}_benchmark_result.json"

    local all_results=()

    if [ "$selected_workload" == "all" ]; then
        for workload in "${WORKLOADS[@]}"; do
            while IFS= read -r result; do
                all_results+=("$result")
            done < <(run_single_workload "$workload")
        done
    else
        # Check if workload is valid
        if [[ ! " ${WORKLOADS[@]} " =~ " ${selected_workload} " ]]; then
            echo -e "${RED}Invalid workload: ${selected_workload}${NC}"
            usage
        fi
        while IFS= read -r result; do
            all_results+=("$result")
        done < <(run_single_workload "$selected_workload")
    fi

    # Generate final JSON
    echo "[" > "${RESULT_JSON}"
    for i in "${!all_results[@]}"; do
        if [ $i -gt 0 ]; then echo "," >> "${RESULT_JSON}"; fi
        echo "  ${all_results[$i]}" >> "${RESULT_JSON}"
    done
    echo "]" >> "${RESULT_JSON}"

    echo -e "\n${GREEN}Benchmark complete! Results saved to ${RESULT_JSON}${NC}"
    cat "${RESULT_JSON}"
}

main "$@"

