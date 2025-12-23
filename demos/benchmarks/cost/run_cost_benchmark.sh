#!/bin/bash
set -e

GREEN='\033[1;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

SCRIPT_DIR=$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )
BOMFILE=${SCRIPT_DIR}/cost.yaml
RESULTS_DIR=${SCRIPT_DIR}/results

FIO=fio
FIO_SRC=${SCRIPT_DIR}/../fio/fio_src/${FIO}

# Check if fio is built
if [ ! -e ${FIO_SRC} ]; then
    echo "Error: cannot find '${FIO}' in ../fio/fio_src/"
    echo "Please build fio first by running:"
    echo "  cd ../fio && ./download_and_build_fio.sh"
    exit 1
fi

# Create results directory
mkdir -p ${RESULTS_DIR}

# Function to configure Occlum
configure_occlum() {
    local TCS_NUM=$(($(nproc) * 2))

    new_json="$(jq --argjson THREAD_NUM ${TCS_NUM} '
        .resource_limits.user_space_size="2500MB" |
        .resource_limits.user_space_max_size = "2500MB" |
        .resource_limits.kernel_space_heap_size = "2000MB" |
        .resource_limits.kernel_space_heap_max_size="2000MB" |
        .resource_limits.max_num_of_threads = $THREAD_NUM |
        .mount += [{
            "target": "/ext2",
            "type": "ext2",
            "options": {
                "disk_size": "50GB",
                "disk_name": "sworndisk",
                "stat_cost": true
            }
        }]' Occlum.json)" && \
    echo "${new_json}" > Occlum.json
}

echo -e "${GREEN}========================================${NC}"
echo -e "${GREEN}  Cost Statistics Benchmark with FIO${NC}"
echo -e "${GREEN}========================================${NC}"
echo ""

# All tests
TESTS=("seq-write" "rand-write" "seq-read" "rand-read")

for TEST in "${TESTS[@]}"; do
    echo -e "${YELLOW}Running ${TEST} test...${NC}"

    cd ${SCRIPT_DIR}
    rm -rf occlum_instance
    occlum new occlum_instance
    cd occlum_instance

    configure_occlum

    rm -rf image
    copy_bom -f ${BOMFILE} --root image --include-dir /opt/occlum/etc/template
    occlum build

    echo -e "${GREEN}Running: occlum run /bin/${FIO} /configs/${TEST}.fio${NC}"
    occlum run /bin/${FIO} "/configs/${TEST}.fio" 2>&1 | tee ${RESULTS_DIR}/${TEST}.log

    echo ""
    echo -e "${GREEN}${TEST} test completed.${NC}"
    echo ""
    cd ${SCRIPT_DIR}
done

echo -e "${GREEN}========================================${NC}"
echo -e "${GREEN}  All tests completed!${NC}"
echo -e "${GREEN}  Results directory: ${RESULTS_DIR}${NC}"
echo -e "${GREEN}========================================${NC}"
echo ""
echo "Cost statistics (CPU cycles) are at the end of each log file."
echo "Read tests automatically reset counters on first read to exclude layout overhead."
