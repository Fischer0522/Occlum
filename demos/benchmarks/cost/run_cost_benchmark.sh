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

# Write tests (single phase)
WRITE_TESTS=("seq-write" "rand-write")

# Read tests (two phases: layout + read from /dev/sworndisk)
READ_TESTS=("seq-read" "rand-read")

# Run write tests
for TEST in "${WRITE_TESTS[@]}"; do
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

# Run read tests (two phases, same occlum_instance to preserve sworndisk.image)
for TEST in "${READ_TESTS[@]}"; do
    echo -e "${YELLOW}Running ${TEST} test (Phase 1: Layout)...${NC}"

    cd ${SCRIPT_DIR}
    rm -rf occlum_instance
    occlum new occlum_instance
    cd occlum_instance

    configure_occlum

    rm -rf image
    copy_bom -f ${BOMFILE} --root image --include-dir /opt/occlum/etc/template
    occlum build

    # Phase 1: Layout - create file to populate sworndisk
    echo -e "${GREEN}Running: occlum run /bin/${FIO} /configs/${TEST}-layout.fio${NC}"
    occlum run /bin/${FIO} "/configs/${TEST}-layout.fio" 2>&1 | tee ${RESULTS_DIR}/${TEST}-layout.log

    echo -e "${YELLOW}Running ${TEST} test (Phase 2: Read from /dev/sworndisk)...${NC}"

    # Phase 2: Read directly from /dev/sworndisk (skips ext2 file layout)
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
echo "Cost statistics (CPU cycles) are printed on sync/fsync and at process exit."
echo "Read tests: Phase 1 populates sworndisk, Phase 2 reads directly from /dev/sworndisk."
