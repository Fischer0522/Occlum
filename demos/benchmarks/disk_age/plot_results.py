#!/usr/bin/env python3
"""
Visualize disk aging experiment results.
Generates plots similar to StrataDisk paper Figure 15.
"""

import json
import sys
import matplotlib.pyplot as plt
import matplotlib
matplotlib.use('Agg')  # Use non-interactive backend

def load_results(json_file):
    """Load results from JSON file."""
    try:
        with open(json_file, 'r') as f:
            return json.load(f)
    except FileNotFoundError:
        print(f"Error: Results file not found: {json_file}")
        sys.exit(1)
    except json.JSONDecodeError:
        print(f"Error: Invalid JSON in {json_file}")
        sys.exit(1)

def plot_throughput(data, output_file='disk_aging_throughput.png'):
    """
    Plot throughput vs. disk utilization.
    Similar to StrataDisk Figure 15(b).
    """
    plt.figure(figsize=(10, 6))

    colors = {'sworndisk': '#2E86AB', 'cryptdisk': '#A23B72', 'ext4disk': '#F18F01'}
    markers = {'sworndisk': 'o', 'cryptdisk': 's', 'ext4disk': '^'}
    labels = {'sworndisk': 'SwornDisk',
              'cryptdisk': 'CryptDisk',
              'ext4disk': 'Ext4Disk'}

    for disk_name, results in data['results'].items():
        fill_levels = results['fill_levels']
        throughputs = results['throughputs']

        plt.plot(fill_levels, throughputs,
                marker=markers.get(disk_name, 'o'),
                color=colors.get(disk_name, 'blue'),
                linewidth=2,
                markersize=8,
                label=labels.get(disk_name, disk_name.title()))

    plt.xlabel('Disk Utilization (%)', fontsize=12, fontweight='bold')
    plt.ylabel('Throughput (MB/s)', fontsize=12, fontweight='bold')
    plt.title(f'Disk Aging: Random Write Throughput vs. Fill Level\n'
              f'(Disk Size: {data["disk_size_gb"]}GB)',
              fontsize=14, fontweight='bold')
    plt.legend(fontsize=11, loc='best')
    plt.grid(True, alpha=0.3, linestyle='--')
    plt.tight_layout()

    plt.savefig(output_file, dpi=300, bbox_inches='tight')
    print(f"Throughput plot saved to: {output_file}")

def plot_degradation(data, output_file='disk_aging_degradation.png'):
    """
    Plot performance degradation (normalized to baseline at 10% fill).
    Shows relative performance as disk fills up.
    """
    plt.figure(figsize=(10, 6))

    colors = {'sworndisk': '#2E86AB', 'cryptdisk': '#A23B72', 'ext4disk': '#F18F01'}
    markers = {'sworndisk': 'o', 'cryptdisk': 's', 'ext4disk': '^'}
    labels = {'sworndisk': 'SwornDisk',
              'cryptdisk': 'CryptDisk',
              'ext4disk': 'Ext4Disk'}

    for disk_name, results in data['results'].items():
        fill_levels = results['fill_levels']
        throughputs = results['throughputs']

        # Normalize to baseline (first measurement at 10% fill)
        baseline = throughputs[0]
        normalized = [(t / baseline) * 100 for t in throughputs]

        plt.plot(fill_levels, normalized,
                marker=markers.get(disk_name, 'o'),
                color=colors.get(disk_name, 'blue'),
                linewidth=2,
                markersize=8,
                label=labels.get(disk_name, disk_name.title()))

    plt.xlabel('Disk Utilization (%)', fontsize=12, fontweight='bold')
    plt.ylabel('Relative Performance (%)', fontsize=12, fontweight='bold')
    plt.title(f'Disk Aging: Performance Degradation\n'
              f'(Normalized to 10% fill level)',
              fontsize=14, fontweight='bold')
    plt.legend(fontsize=11, loc='best')
    plt.grid(True, alpha=0.3, linestyle='--')
    plt.axhline(y=100, color='gray', linestyle='--', linewidth=1, alpha=0.5)
    plt.tight_layout()

    plt.savefig(output_file, dpi=300, bbox_inches='tight')
    print(f"Degradation plot saved to: {output_file}")

def print_summary(data):
    """Print summary statistics."""
    print("\n" + "="*60)
    print("DISK AGING EXPERIMENT SUMMARY")
    print("="*60)
    print(f"Disk Size: {data['disk_size_gb']}GB")
    print(f"Fill Step: {data['fill_step_percent']}%")
    print("="*60)

    for disk_name, results in data['results'].items():
        print(f"\n{disk_name.upper()} (Random Write):")
        throughputs = results['throughputs']
        fill_levels = results['fill_levels']

        baseline = throughputs[0]
        final = throughputs[-1]
        degradation = ((baseline - final) / baseline) * 100

        print(f"  Baseline (10% fill): {baseline:.2f} MB/s")
        print(f"  Final (90% fill):    {final:.2f} MB/s")
        print(f"  Degradation:         {degradation:.2f}%")
        print(f"  Min throughput:      {min(throughputs):.2f} MB/s at {fill_levels[throughputs.index(min(throughputs))]}%")
        print(f"  Max throughput:      {max(throughputs):.2f} MB/s at {fill_levels[throughputs.index(max(throughputs))]}%")

    print("\n" + "="*60)

def main():
    if len(sys.argv) > 1:
        json_file = sys.argv[1]
    else:
        json_file = 'results/disk_age_results.json'
    
    print(f"Loading results from: {json_file}")
    data = load_results(json_file)
    
    # Generate plots
    plot_throughput(data)
    plot_degradation(data)
    
    # Print summary
    print_summary(data)
    
    print("\nVisualization complete!")

if __name__ == '__main__':
    main()

