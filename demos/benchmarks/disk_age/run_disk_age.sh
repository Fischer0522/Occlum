#!/bin/bash
set -e

GREEN='\033[1;32m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
RED='\033[1;31m'
NC='\033[0m'

SCRIPT_DIR=$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )
FIO_DIR="${SCRIPT_DIR}/../fio"
BOMFILE="${SCRIPT_DIR}/disk_age.yaml"
OUTPUT_DIR="${SCRIPT_DIR}/results"
RESULT_CSV="${OUTPUT_DIR}/disk_age_results.csv"
RESULT_JSON="${OUTPUT_DIR}/disk_age_results.json"

# Disk configuration
DISK_SIZE_GB=50
DISK_NAME="sworndisk"
TEST_PATH="/ext2/disk-age-test"

# Aging parameters
FILL_STEP_PERCENT=10  # Fill 10% of disk at each step
MAX_FILL_PERCENT=90   # Stop at 90% full

# Test configuration
FILL_METHOD="seq-write"    # Use sequential write to fill disk
TEST_METHOD="rand-write"   # Use random write to test performance

function check_fio() {
    if [ ! -e ${FIO_DIR}/fio_src/fio ]; then
        echo -e "${RED}Error: fio not found. Building fio first...${NC}"
        cd ${FIO_DIR}
        ./download_and_build_fio.sh
        cd ${SCRIPT_DIR}
    fi
}

function init_occlum_instance() {
    local instance_name=${1:-"occlum_instance"}

    echo -e "${YELLOW}Initializing Occlum instance: ${instance_name}...${NC}"

    rm -rf ${instance_name} && occlum new ${instance_name}
    cd ${instance_name}

    TCS_NUM=$(($(nproc) * 2))

    # Configure Occlum with ext2 mount for SwornDisk
    new_json="$(jq --argjson THREAD_NUM ${TCS_NUM} \
        --arg DISK_SIZE "${DISK_SIZE_GB}GB" \
        --arg DISK_NAME "$DISK_NAME" '
        .resource_limits.user_space_size="1000MB" |
        .resource_limits.user_space_max_size = "1000MB" |
        .resource_limits.kernel_space_heap_size = "2000MB" |
        .resource_limits.kernel_space_heap_max_size="2000MB" |
        .resource_limits.max_num_of_threads = $THREAD_NUM |
        .mount += [{"target": "/ext2", "type": "ext2", "options": {
            "disk_size": $DISK_SIZE,
            "disk_name": $DISK_NAME
        }}]' Occlum.json)"
    echo "${new_json}" > Occlum.json

    rm -rf image
    copy_bom -f $BOMFILE --root image --include-dir /opt/occlum/etc/template
    occlum build
    cd ..
}

function calculate_size() {
    local fill_percent=$1
    local disk_size_bytes=$((DISK_SIZE_GB * 1024 * 1024 * 1024))
    local fill_bytes=$((disk_size_bytes * fill_percent / 100))
    echo $fill_bytes
}

function fill_disk() {
    local instance_name=$1
    local fill_percent=$2
    local size_bytes=$3

    echo -e "${BLUE}Filling disk to ${fill_percent}% (writing $((size_bytes / 1024 / 1024 / 1024))GB)...${NC}"

    cd ${instance_name}
    occlum run /bin/fio \
        --filename="${TEST_PATH}" \
        --size=${size_bytes} \
        "/configs/disk_age_seq_write.fio" > /dev/null 2>&1
    cd ..

    echo -e "${GREEN}Disk filled to ${fill_percent}%${NC}"
}

function test_performance() {
    local instance_name=$1
    local fill_percent=$2
    local test_size_bytes=$3

    echo -e "${BLUE}Testing random write performance at ${fill_percent}% fill...${NC}"

    cd ${instance_name}
    local output=$(occlum run /bin/fio \
        --filename="${TEST_PATH}-perf" \
        --size=${test_size_bytes} \
        "/configs/disk_age_rand_write.fio" 2>&1)
    cd ..

    # Parse throughput from fio output (try multiple patterns)
    local throughput=$(echo "$output" | grep -oP 'WRITE:.*bw=\K[0-9.]+[KMGT]?i?B/s' | head -1)

    # If first pattern fails, try alternative patterns
    if [ -z "$throughput" ]; then
        throughput=$(echo "$output" | grep -oP 'bw=\K[0-9.]+[KMGT]?i?B/s' | head -1)
    fi

    if [ -z "$throughput" ]; then
        echo -e "${RED}Warning: Failed to parse throughput from FIO output${NC}" >&2
        echo "0"
    else
        echo "$throughput"
    fi
}

function parse_throughput_to_mbs() {
    local throughput_str=$1

    if [ -z "$throughput_str" ] || [ "$throughput_str" = "0" ]; then
        echo "0"
        return
    fi

    # Extract number and unit
    local value=$(echo "$throughput_str" | grep -oP '^[0-9.]+')
    local unit=$(echo "$throughput_str" | grep -oP '[KMGT]?i?B/s$')

    # Handle empty value
    if [ -z "$value" ]; then
        echo "0"
        return
    fi

    # Convert to MB/s
    case $unit in
        "KiB/s"|"KB/s")
            echo "scale=2; $value / 1024" | bc
            ;;
        "MiB/s"|"MB/s")
            echo "$value"
            ;;
        "GiB/s"|"GB/s")
            echo "scale=2; $value * 1024" | bc
            ;;
        "B/s")
            echo "scale=2; $value / 1024 / 1024" | bc
            ;;
        *)
            echo -e "${YELLOW}Warning: Unknown unit '$unit', returning raw value${NC}" >&2
            echo "$value"
            ;;
    esac
}

function run_aging_experiment() {
    echo -e "${GREEN}========== Starting Disk Aging Experiment ==========${NC}"
    echo -e "${YELLOW}Disk Type: ${DISK_NAME}${NC}"
    echo -e "${YELLOW}Strategy: Fill disk with sequential writes, test with random writes${NC}"
    echo -e "${YELLOW}Note: Each test uses a fresh Occlum instance to avoid interference${NC}\n"

    # Initialize CSV file with header
    echo "disk_name,fill_percent,throughput_mbs" > "$RESULT_CSV"
    echo -e "${GREEN}Initialized CSV file: ${RESULT_CSV}${NC}"

    # Performance test size (1GB for random write test)
    local test_size_bytes=$((1 * 1024 * 1024 * 1024))

    # Cumulative fill size (total data written so far)
    local cumulative_bytes=0

    # Run tests at each fill level
    for fill_percent in $(seq $FILL_STEP_PERCENT $FILL_STEP_PERCENT $MAX_FILL_PERCENT); do
        echo -e "\n${YELLOW}========== Fill Level: ${fill_percent}% ==========${NC}"

        # Create a unique instance name for this fill level
        local instance_name="occlum_instance_${fill_percent}"

        # Step 1: Initialize fresh Occlum instance
        init_occlum_instance "$instance_name"

        # Step 2: Fill disk to target level with sequential writes
        # We need to write the cumulative amount to reach this fill level
        cumulative_bytes=$(calculate_size $fill_percent)
        fill_disk "$instance_name" "$fill_percent" "$cumulative_bytes"

        # Step 3: Test performance with random writes
        local throughput_str=$(test_performance "$instance_name" "$fill_percent" "$test_size_bytes")
        local throughput_mbs=$(parse_throughput_to_mbs "$throughput_str")

        # Step 4: Save result to CSV immediately
        echo "${DISK_NAME},${fill_percent},${throughput_mbs}" >> "$RESULT_CSV"
        echo -e "${GREEN}✓ Fill: ${fill_percent}% | Random Write Throughput: ${throughput_mbs} MB/s${NC}"
        echo -e "${GREEN}  Result saved to CSV${NC}"

        # Step 5: Clean up this instance to save space
        echo -e "${BLUE}Cleaning up ${instance_name}...${NC}"
        rm -rf "$instance_name"
    done

    echo -e "\n${GREEN}All results saved to ${RESULT_CSV}${NC}"
}



function generate_json_report() {
    echo -e "${YELLOW}Generating JSON report from CSV...${NC}"

    # Check if CSV file exists and has data
    if [ ! -f "${RESULT_CSV}" ]; then
        echo -e "${RED}Error: CSV file not found: ${RESULT_CSV}${NC}"
        return 1
    fi

    local line_count=$(wc -l < "${RESULT_CSV}")
    if [ "$line_count" -le 1 ]; then
        echo -e "${RED}Error: CSV file has no data (only header)${NC}"
        return 1
    fi

    echo -e "${BLUE}CSV file has $((line_count - 1)) data rows${NC}"

    # Read CSV and convert to JSON
    # Pass shell variables as command line arguments to Python
    python3 - "${RESULT_CSV}" "${RESULT_JSON}" "${DISK_SIZE_GB}" "${FILL_STEP_PERCENT}" <<'PYTHON_EOF'
import csv
import json
import sys

if len(sys.argv) != 5:
    print("Error: Missing arguments", file=sys.stderr)
    sys.exit(1)

csv_file = sys.argv[1]
json_file = sys.argv[2]
disk_size_gb = int(sys.argv[3])
fill_step_percent = int(sys.argv[4])

try:
    # Group results by disk_name
    results = {}
    with open(csv_file, 'r') as f:
        reader = csv.DictReader(f)
        for row in reader:
            disk_name = row['disk_name']
            if disk_name not in results:
                results[disk_name] = {
                    'fill_levels': [],
                    'throughputs': []
                }
            results[disk_name]['fill_levels'].append(int(row['fill_percent']))
            results[disk_name]['throughputs'].append(float(row['throughput_mbs']))

    output = {
        'disk_size_gb': disk_size_gb,
        'fill_step_percent': fill_step_percent,
        'results': results
    }

    with open(json_file, 'w') as f:
        json.dump(output, f, indent=2)

    print(f"✓ JSON report generated: {json_file}")
    print(f"  Disk types: {list(results.keys())}")
    for disk_name, data in results.items():
        print(f"  {disk_name}: {len(data['fill_levels'])} data points")

except Exception as e:
    print(f"Error generating JSON: {e}", file=sys.stderr)
    sys.exit(1)
PYTHON_EOF

    if [ $? -eq 0 ]; then
        echo -e "${GREEN}JSON report generated successfully${NC}"
    else
        echo -e "${RED}Failed to generate JSON report${NC}"
        return 1
    fi
}

function print_summary() {
    echo ""
    echo -e "${GREEN}========================================${NC}"
    echo -e "${GREEN}  Disk Aging Experiment Complete!${NC}"
    echo -e "${GREEN}========================================${NC}"
    echo ""
    echo -e "Disk Size: ${DISK_SIZE_GB}GB"
    echo -e "Disk Type: ${DISK_NAME}"
    echo -e "Fill Step: ${FILL_STEP_PERCENT}%"
    echo ""
    echo -e "Results saved to:"
    echo -e "  - CSV: ${RESULT_CSV}"
    echo -e "  - JSON: ${RESULT_JSON}"
    echo ""
}

function main() {
    mkdir -p "${OUTPUT_DIR}"

    # Check if fio is available
    check_fio

    # Run aging experiment (will create instances as needed)
    run_aging_experiment

    # Generate JSON report
    generate_json_report

    # Print summary
    print_summary
}

main "$@"

