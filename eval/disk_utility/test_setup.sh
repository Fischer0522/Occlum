#!/bin/bash
# Quick test script to verify the disk aging setup without running full experiment

set -e

GREEN='\033[1;32m'
YELLOW='\033[1;33m'
RED='\033[1;31m'
NC='\033[0m'

SCRIPT_DIR=$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )
FIO_DIR="${SCRIPT_DIR}/../fio"

echo -e "${YELLOW}Testing Disk Aging Experiment Setup...${NC}\n"

# Check 1: FIO binary
echo -n "Checking FIO binary... "
if [ -e ${FIO_DIR}/fio_src/fio ]; then
    echo -e "${GREEN}OK${NC}"
else
    echo -e "${RED}MISSING${NC}"
    echo "  Run: cd ${FIO_DIR} && ./download_and_build_fio.sh"
    exit 1
fi

# Check 2: Config files
echo -n "Checking config files... "
if [ -f "${SCRIPT_DIR}/configs/disk_age_seq_write.fio" ] && \
   [ -f "${SCRIPT_DIR}/configs/disk_age_rand_write.fio" ]; then
    echo -e "${GREEN}OK${NC}"
else
    echo -e "${RED}MISSING${NC}"
    exit 1
fi

# Check 3: Python for visualization
echo -n "Checking Python3... "
if command -v python3 &> /dev/null; then
    echo -e "${GREEN}OK${NC}"
else
    echo -e "${YELLOW}WARNING${NC} - Python3 not found, visualization will not work"
fi

# Check 4: Required Python packages
echo -n "Checking matplotlib... "
if python3 -c "import matplotlib" 2>/dev/null; then
    echo -e "${GREEN}OK${NC}"
else
    echo -e "${YELLOW}WARNING${NC} - matplotlib not found"
    echo "  Install: pip3 install matplotlib"
fi

# Check 5: jq for JSON processing
echo -n "Checking jq... "
if command -v jq &> /dev/null; then
    echo -e "${GREEN}OK${NC}"
else
    echo -e "${RED}MISSING${NC}"
    echo "  Install: apt-get install jq"
    exit 1
fi

# Check 6: bc for calculations
echo -n "Checking bc... "
if command -v bc &> /dev/null; then
    echo -e "${GREEN}OK${NC}"
else
    echo -e "${RED}MISSING${NC}"
    echo "  Install: apt-get install bc"
    exit 1
fi

# Check 7: Occlum
echo -n "Checking Occlum... "
if command -v occlum &> /dev/null; then
    echo -e "${GREEN}OK${NC}"
else
    echo -e "${RED}MISSING${NC}"
    echo "  Occlum not found in PATH"
    exit 1
fi

echo ""
echo -e "${GREEN}========================================${NC}"
echo -e "${GREEN}  All checks passed!${NC}"
echo -e "${GREEN}========================================${NC}"
echo ""
echo "You can now run the disk aging experiment:"
echo "  ./run_disk_age.sh"
echo ""
echo "To visualize results after the experiment:"
echo "  ./plot_results.py results/disk_age_results.json"
echo ""

