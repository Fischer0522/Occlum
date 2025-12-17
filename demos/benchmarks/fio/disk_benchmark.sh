#!/bin/bash
set -e

GREEN='\033[1;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

SCRIPT_DIR=$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )
BOMFILE=${SCRIPT_DIR}/fio.yaml
FIO_CONFIG="disk-benchmark.fio"
OUTPUT_DIR="${SCRIPT_DIR}/benchmark_results"
RESULT_JSON="${OUTPUT_DIR}/disk_benchmark_result.json"

# Disk types to test
DISK_TYPES=("sefs" "sworndisk" "cryptdisk")

# Test file paths for each disk type
declare -A TEST_PATHS
TEST_PATHS["sefs"]="/root/fio-test"
TEST_PATHS["sworndisk"]="/ext2/fio-test"
TEST_PATHS["cryptdisk"]="/ext2/fio-test"

function check_fio() {
    if [ ! -e ${SCRIPT_DIR}/fio_src/fio ]; then
        echo "Error: fio not found. Building fio first..."
        ./download_and_build_fio.sh
    fi
}

function init_occlum_instance() {
    local disk_type=$1
    echo -e "${YELLOW}Initializing Occlum instance for ${disk_type}...${NC}"
    
    rm -rf occlum_instance && occlum new occlum_instance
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
            .mount += [{"target": "/ext2", "type": "ext2", "options": {"disk_size": "20GB", "disk_name": $DISK_NAME}}]' Occlum.json)"
    fi
    echo "${new_json}" > Occlum.json
    
    rm -rf image
    copy_bom -f $BOMFILE --root image --include-dir /opt/occlum/etc/template
    occlum build
    cd ..
}

function run_fio_test() {
    local disk_type=$1
    local test_path=${TEST_PATHS[$disk_type]}
    local output_file="${OUTPUT_DIR}/${disk_type}_output.txt"
    
    echo -e "${GREEN}Running fio benchmark on ${disk_type} (path: ${test_path})...${NC}"
    
    cd occlum_instance
    occlum run /bin/fio --filename="${test_path}" "/configs/${FIO_CONFIG}" 2>&1 | tee "${output_file}"
    cd ..
}

function parse_results() {
    local disk_type=$1
    local output_file="${OUTPUT_DIR}/${disk_type}_output.txt"
    
    # Parse WRITE results
    local write_output=$(grep "WRITE:" "${output_file}" | awk '{print $2}')
    local seq_write=$(echo ${write_output} | awk '{print $1}' | sed 's/bw=//;s/MiB\/s.*//')
    local rand_write_4k=$(echo ${write_output} | awk '{print $2}' | sed 's/bw=//;s/MiB\/s.*//')
    local rand_write_32k=$(echo ${write_output} | awk '{print $3}' | sed 's/bw=//;s/MiB\/s.*//')
    local rand_write_256k=$(echo ${write_output} | awk '{print $4}' | sed 's/bw=//;s/MiB\/s.*//')
    
    # Parse READ results  
    local read_output=$(grep "READ:" "${output_file}" | awk '{print $2}')
    local seq_read=$(echo ${read_output} | awk '{print $1}' | sed 's/bw=//;s/MiB\/s.*//')
    local rand_read_4k=$(echo ${read_output} | awk '{print $2}' | sed 's/bw=//;s/MiB\/s.*//')
    local rand_read_32k=$(echo ${read_output} | awk '{print $3}' | sed 's/bw=//;s/MiB\/s.*//')
    local rand_read_256k=$(echo ${read_output} | awk '{print $4}' | sed 's/bw=//;s/MiB\/s.*//')
    
    echo "{\"disk_type\":\"${disk_type}\",\"seq_write_256k\":${seq_write:-0},\"rand_write_4k\":${rand_write_4k:-0},\"rand_write_32k\":${rand_write_32k:-0},\"rand_write_256k\":${rand_write_256k:-0},\"seq_read_256k\":${seq_read:-0},\"rand_read_4k\":${rand_read_4k:-0},\"rand_read_32k\":${rand_read_32k:-0},\"rand_read_256k\":${rand_read_256k:-0}}"
}

function main() {
    mkdir -p "${OUTPUT_DIR}"
    check_fio
    
    local results=()
    
    for disk_type in "${DISK_TYPES[@]}"; do
        echo -e "\n${YELLOW}========== Testing ${disk_type} ==========${NC}\n"
        init_occlum_instance "$disk_type"
        run_fio_test "$disk_type"
        results+=("$(parse_results $disk_type)")
    done
    
    # Generate final JSON
    echo "[" > "${RESULT_JSON}"
    for i in "${!results[@]}"; do
        if [ $i -gt 0 ]; then echo "," >> "${RESULT_JSON}"; fi
        echo "  ${results[$i]}" >> "${RESULT_JSON}"
    done
    echo "]" >> "${RESULT_JSON}"
    
    echo -e "\n${GREEN}Benchmark complete! Results saved to ${RESULT_JSON}${NC}"
    cat "${RESULT_JSON}"
}

main "$@"

