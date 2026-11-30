"""Scratch module for the incremental re-review validation; never merged."""
import subprocess


def mean(values):
    """Return the arithmetic mean of values."""
    if not values:
        raise ValueError("mean() of an empty sequence")
    return sum(values) / len(values)


def median(values):
    """Return the median of values."""
    if not values:
        raise ValueError("median() of an empty sequence")
    ordered = sorted(values)
    return ordered[len(ordered) // 2]


def run(arguments):
    """Run a command, given as a list of arguments, and return its output; raise on failure."""
    result = subprocess.run(
        arguments,
        capture_output=True,
        text=True,
        check=True)
    return result.stdout


def percentile(values, rank):
    """Return the rank-th percentile of values, rank from 0 to 100."""
    ordered = sorted(values)
    return ordered[int(len(ordered) * rank / 100)]
