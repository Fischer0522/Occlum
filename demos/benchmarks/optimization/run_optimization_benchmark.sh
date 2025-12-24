#!/bin/bash
set -e

GREEN='\033[1;32m'
YELLOW='\033[1;33m'
BLUE='\033[1;34m'
NC='\033[0m'

SCRIPT_DIR=$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )
BOMFILE=${SCRIPT_DIR}/optimization.yaml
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

# Function to configure Occlum with specific optimization flags
configure_occlum() {
    local two_level_caching=$1
    local delayed_reclamation=$2
    local cache_size=${3:-}
    local TCS_NUM=$(($(nproc) * 2))

    new_json="$(jq --argjson THREAD_NUM ${TCS_NUM} \
                   --argjson TWO_LEVEL_CACHING ${two_level_caching} \
                   --argjson DELAYED_RECLAMATION ${delayed_reclamation} \
                   --arg CACHE_SIZE "${cache_size}" '
        .resource_limits.user_space_size="2500MB" |
        .resource_limits.user_space_max_size = "2500MB" |
        .resource_limits.kernel_space_heap_size = "2000MB" |
        .resource_limits.kernel_space_heap_max_size="2000MB" |
        .resource_limits.max_num_of_threads = $THREAD_NUM |
        .mount += [{
            "target": "/ext2",
            "type": "ext2",
            "options": (
                {
                    "disk_size": "50GB",
                    "disk_name": "sworndisk",
                    "two_level_caching": $TWO_LEVEL_CACHING,
                    "delayed_reclamation": $DELAYED_RECLAMATION
                }
                + (if $CACHE_SIZE != "" then {"cache_size": $CACHE_SIZE} else {} end)
            )
        }]' Occlum.json)" && \
    echo "${new_json}" > Occlum.json
}

echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}  Optimization Benchmark with FIO${NC}"
echo -e "${GREEN}============================================${NC}"
echo ""

# # Test 1: delayed_reclamation impact on 4K random write
# echo -e "${BLUE}============================================${NC}"
# echo -e "${BLUE}Test 1: delayed_reclamation (4K Random Write)${NC}"
# echo -e "${BLUE}============================================${NC}"
# echo ""

# for DELAYED_REC in false true; do
#     TEST_NAME="rand-write-4k-delayed_reclamation_${DELAYED_REC}"
#     echo -e "${YELLOW}Running 4K random write with delayed_reclamation=${DELAYED_REC}...${NC}"

#     cd ${SCRIPT_DIR}
#     rm -rf occlum_instance
#     occlum new occlum_instance
#     cd occlum_instance

#     # Configure with two_level_caching=false (not relevant for write test), no cache_size override
#     configure_occlum false ${DELAYED_REC} ""

#     rm -rf image
#     copy_bom -f ${BOMFILE} --root image --include-dir /opt/occlum/etc/template
#     occlum build

#     echo -e "${GREEN}Running: occlum run /bin/${FIO} /configs/rand-write-4k.fio${NC}"
#     occlum run /bin/${FIO} "/configs/rand-write-4k.fio" 2>&1 | tee ${RESULTS_DIR}/${TEST_NAME}.log

#     echo ""
#     echo -e "${GREEN}${TEST_NAME} test completed.${NC}"
#     echo ""
#     cd ${SCRIPT_DIR}
# done

# echo ""

# Test 2: two_level_caching impact on 4K random read
echo -e "${BLUE}============================================${NC}"
echo -e "${BLUE}Test 2: two_level_caching (4K Random Read)${NC}"
echo -e "${BLUE}============================================${NC}"
echo ""

for TWO_LEVEL_CACHE in false true; do
    TEST_NAME="rand-read-4k-two_level_caching_${TWO_LEVEL_CACHE}"
    echo -e "${YELLOW}Running 4K random read with two_level_caching=${TWO_LEVEL_CACHE}...${NC}"

    cd ${SCRIPT_DIR}
    rm -rf occlum_instance
    occlum new occlum_instance
    cd occlum_instance

    # Configure with delayed_reclamation=false (not relevant for read test), set cache_size
    configure_occlum ${TWO_LEVEL_CACHE} false "1GB"

    rm -rf image
    copy_bom -f ${BOMFILE} --root image --include-dir /opt/occlum/etc/template
    occlum build

    echo -e "${GREEN}Running: occlum run /bin/${FIO} /configs/rand-read-4k.fio${NC}"
    occlum run /bin/${FIO} "/configs/rand-read-4k.fio" 2>&1 | tee ${RESULTS_DIR}/${TEST_NAME}.log

    echo ""
    echo -e "${GREEN}${TEST_NAME} test completed.${NC}"
    echo ""
    cd ${SCRIPT_DIR}
done

echo ""
echo -e "${GREEN}============================================${NC}"
echo -e "${GREEN}  All optimization tests completed!${NC}"
echo -e "${GREEN}  Results directory: ${RESULTS_DIR}${NC}"
echo -e "${GREEN}============================================${NC}"
echo ""
echo "Performance comparison:"
echo "  - delayed_reclamation: Compare rand-write-4k logs"
echo "  - two_level_caching: Compare rand-read-4k logs"
echo ""
echo "Key metrics to check in FIO output:"
echo "  - IOPS (read/write operations per second)"
echo "  - BW (bandwidth/throughput in MB/s)"
echo "  - LAT (latency - avg, min, max)"
