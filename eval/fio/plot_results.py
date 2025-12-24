#!/usr/bin/env python3
import argparse
import json
import sys
from pathlib import Path

import matplotlib.pyplot as plt
import numpy as np


def load_results(path: Path):
    """Load results from benchmark JSON file."""
    if not path.exists():
        raise FileNotFoundError(f"Result file not found: {path}")
    with path.open("r", encoding="utf-8") as f:
        data = json.load(f)
    if not isinstance(data, list):
        raise ValueError("Expected a list of result entries")

    # Map disk types: PfsDisk/sefs -> PfsDisk, sworndisk -> StrataDisk, cryptdisk -> CryptDisk
    disk_type_map = {
        "sefs": "PfsDisk",
        "PfsDisk": "PfsDisk",
        "sworndisk": "StrataDisk",
        "cryptdisk": "CryptDisk"
    }

    # Test names mapping
    test_map = {
        "seq_write_256k": ("Seq.", "write"),
        "rand_write_4k": ("Rnd. 4KB", "write"),
        "rand_write_32k": ("Rnd. 32KB", "write"),
        "rand_write_256k": ("Rnd. 256KB", "write"),
        "seq_read_256k": ("Seq.", "read"),
        "rand_read_4k": ("Rnd. 4KB", "read"),
        "rand_read_32k": ("Rnd. 32KB", "read"),
        "rand_read_256k": ("Rnd. 256KB", "read"),
    }

    # Group results by test type and name
    results = {}

    for entry in data:
        disk_type = entry.get("disk_type", "")
        if disk_type not in disk_type_map:
            continue

        mapped_disk = disk_type_map[disk_type]

        for test_key, (test_name, test_type) in test_map.items():
            if test_key not in entry:
                continue

            value = float(entry[test_key])
            key = (test_type, test_name)

            if key not in results:
                results[key] = {}
            results[key][mapped_disk] = value

    if not results:
        raise ValueError("No valid result entries found in the file")

    return results, "MiB/s"


def plot_grouped_bars(results, unit, out_path: Path):
    """Plot grouped bar chart for multiple disk types."""
    # Separate write and read results
    write_results = {k: v for k, v in results.items() if k[0] == "write"}
    read_results = {k: v for k, v in results.items() if k[0] == "read"}

    # Create figure with two subplots
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(14, 5))

    # Disk types and colors
    disk_types = ["CryptDisk", "PfsDisk", "StrataDisk"]
    colors = ["#FF6B6B", "#95E1D3", "#4A90E2"]  # Red, Green, Blue

    # Plot write results
    if write_results:
        plot_disk_comparison(ax1, write_results, disk_types, colors, unit, "(a) Writes in SGX")

    # Plot read results
    if read_results:
        plot_disk_comparison(ax2, read_results, disk_types, colors, unit, "(b) Reads in SGX")

    plt.tight_layout()
    out_path.parent.mkdir(parents=True, exist_ok=True)
    plt.savefig(out_path, dpi=150, bbox_inches='tight')
    plt.close()


def plot_disk_comparison(ax, results, disk_types, colors, unit, title):
    """Plot comparison of disk types for a set of tests."""
    # Extract test names in specific order: Seq, Rnd 4KB, Rnd 32KB, Rnd 256KB
    test_order = ["Seq.", "Rnd. 4KB", "Rnd. 32KB", "Rnd. 256KB"]
    test_names = [t for t in test_order if t in set(k[1] for k in results.keys())]

    # Prepare data for each disk type
    data_by_disk = {disk: [] for disk in disk_types}
    for test_name in test_names:
        for disk in disk_types:
            # Find matching key
            matching_key = None
            for k in results.keys():
                if k[1] == test_name:
                    matching_key = k
                    break
            if matching_key and disk in results[matching_key]:
                data_by_disk[disk].append(results[matching_key][disk])
            else:
                data_by_disk[disk].append(0)

    # Create grouped bars
    x = np.arange(len(test_names))
    width = 0.25

    for i, (disk, color) in enumerate(zip(disk_types, colors)):
        offset = (i - 1) * width
        bars = ax.bar(x + offset, data_by_disk[disk], width, label=disk, color=color, hatch=['///', 'xxx', '...'][i])

        # Add value labels on bars
        for bar in bars:
            height = bar.get_height()
            if height > 0:
                ax.text(bar.get_x() + bar.get_width()/2., height,
                       f'{height:.0f}',
                       ha='center', va='bottom', fontsize=8)

    ax.set_ylabel(f'Throughput ({unit})')
    ax.set_title(title, fontsize=12, fontweight='bold')
    ax.set_xticks(x)
    ax.set_xticklabels(test_names)
    ax.legend(loc='upper right', fontsize=10)
    ax.set_ylim(0, max(max(v) for v in data_by_disk.values()) * 1.15)
    ax.grid(axis='y', alpha=0.3, linestyle='--')


def main():
    parser = argparse.ArgumentParser(
        description="Plot fio benchmark results comparing multiple disk types."
    )
    parser.add_argument(
        "--input",
        default="benchmark_results/reproduce_result.json",
        type=Path,
        help="Path to the JSON result file (default: benchmark_results/reproduce_result.json)",
    )
    parser.add_argument(
        "--output",
        default="result.png",
        type=Path,
        help="Where to save the plotted figure (default: result.png)",
    )
    args = parser.parse_args()

    try:
        results, unit = load_results(args.input)
        plot_grouped_bars(results, unit, args.output)
        print(f"Chart saved to {args.output}")
    except Exception as e:
        sys.stderr.write(f"Error: {e}\n")
        sys.exit(1)


if __name__ == "__main__":
    main()
