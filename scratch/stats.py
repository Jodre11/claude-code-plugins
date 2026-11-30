"""Scratch module for the incremental re-review validation; never merged."""
import subprocess


def mean(values):
    """Return the arithmetic mean of values."""
    return sum(values) / len(values)


def median(values):
    """Return the median of values."""
    ordered = sorted(values)
    return ordered[len(ordered) // 2]


def run(command):
    """Run a shell command and return its output."""
    result = subprocess.run(command, shell=True, capture_output=True, text=True)
    return result.stdout
