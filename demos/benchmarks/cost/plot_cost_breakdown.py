#!/usr/bin/env python3
"""
Plot cost breakdown charts from benchmark log files.
Generates stacked bar charts for L3 and L2 cost breakdowns.
"""

import json
import re
import sys
import matplotlib.pyplot as plt
import numpy as np
from pathlib import Path

# Define test names and their display labels
TESTS = {
    'seq-write': 'Seq.\nWrite',
    'rand-write': 'Rnd.\nWrite',
    'seq-read': 'Seq.\nRead',
    'rand-read': 'Rnd.\nRead',
}

# L3 components and colors (top to bottom: logical_block_table, block_io, enc, allocation)
# Stack order is reversed (bottom to top)
L3_COMPONENTS = ['allocation', 'encryption', 'block_io', 'logical_block_table']
L3_LABELS = ['User block allocation', 'User block enc/dec', 'User block I/O', 'Logical Block Table']
L3_COLORS = ['#A5A5A5', '#FFC000', '#ED7D31', '#4472C4']

# L2 components and colors
L2_COMPONENTS = ['wal', 'memtable', 'compaction', 'sstable_lookup']
L2_LABELS = ['WAL', 'MemTable', 'Compaction', 'SSTable lookup']
L2_COLORS = ['#B4C7E7', '#2F5597', '#1F4E79', '#002060']


def extract_json_from_log(log_path):
    """Extract JSON data from log file."""
    with open(log_path, 'r') as f:
        content = f.read()
    
    # Find JSON block between markers
    pattern = r'={10} COST_STATS_JSON ={10}\s*(\{.*?\})\s*={37}'
    match = re.search(pattern, content, re.DOTALL)
    
    if not match:
        print(f"Warning: No JSON data found in {log_path}")
        return None
    
    try:
        return json.loads(match.group(1))
    except json.JSONDecodeError as e:
        print(f"Warning: Failed to parse JSON in {log_path}: {e}")
        return None


def plot_stacked_bar(ax, data, components, labels, colors, title):
    """Plot a stacked bar chart."""
    x = np.arange(len(data))
    width = 0.5

    bottom = np.zeros(len(data))

    for i, (comp, label, color) in enumerate(zip(components, labels, colors)):
        values = [d.get(comp, 0) for d in data.values()]
        bars = ax.bar(x, values, width, bottom=bottom, label=label, color=color)

        # Add percentage labels
        for j, (bar, val) in enumerate(zip(bars, values)):
            if val >= 5:  # Only show label if >= 5%
                ax.text(bar.get_x() + bar.get_width()/2, bottom[j] + val/2,
                       f'{val:.0f}%', ha='center', va='center', fontsize=10,
                       color='white' if color in ['#1F4E79', '#002060', '#2F5597', '#4472C4'] else 'black')

        bottom += values

    ax.set_xticks(x)
    ax.set_xticklabels(list(data.keys()), fontsize=10)
    ax.set_ylim(0, 100)
    ax.set_yticks([])  # Hide y-axis ticks like in reference
    ax.spines['top'].set_visible(False)
    ax.spines['right'].set_visible(False)
    ax.spines['left'].set_visible(False)
    # Title at bottom
    ax.set_xlabel(title, fontsize=12, fontweight='bold')


def main():
    results_dir = Path(__file__).parent / 'results'
    
    if not results_dir.exists():
        print(f"Error: Results directory not found: {results_dir}")
        sys.exit(1)
    
    # Collect data from log files
    l3_data = {}
    l2_data = {}
    
    for test_name, label in TESTS.items():
        log_path = results_dir / f'{test_name}.log'
        if not log_path.exists():
            print(f"Warning: Log file not found: {log_path}")
            continue
        
        data = extract_json_from_log(log_path)
        if data:
            l3_data[label] = data.get('L3', {})
            l2_data[label] = data.get('L2', {})
    
    if not l3_data:
        print("Error: No data found in any log files")
        sys.exit(1)
    
    # Create figure - shorter height to match reference
    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(12, 3.5))

    plot_stacked_bar(ax1, l3_data, L3_COMPONENTS, L3_LABELS, L3_COLORS,
                     '(a) Cost breakdown in L3')
    plot_stacked_bar(ax2, l2_data, L2_COMPONENTS, L2_LABELS, L2_COLORS,
                     '(b) Cost breakdown in L2')

    # Add legends at top of each subplot (single row with 4 items)
    ax1.legend(loc='upper center', bbox_to_anchor=(0.5, 1.18), ncol=2, fontsize=8, frameon=False)
    ax2.legend(loc='upper center', bbox_to_anchor=(0.5, 1.18), ncol=2, fontsize=8, frameon=False)

    # Adjust layout
    plt.subplots_adjust(top=0.85, bottom=0.18, wspace=0.25)
    
    # Save figure
    output_path = results_dir / 'cost_breakdown.png'
    plt.savefig(output_path, dpi=150, bbox_inches='tight')
    print(f"Chart saved to: {output_path}")
    
    plt.show()


if __name__ == '__main__':
    main()

