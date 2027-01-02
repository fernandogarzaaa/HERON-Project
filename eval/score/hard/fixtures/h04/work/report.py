"""Orders per week. Usage: python3 report.py orders.csv"""
import csv
import sys
from collections import Counter
from datetime import date


def weekly(rows):
    counts = Counter()
    for row in rows:
        day = date.fromisoformat(row["date"])
        counts[day.isocalendar()[1]] += 1
    return counts


def main(path):
    with open(path, newline="") as handle:
        counts = weekly(csv.DictReader(handle))
    for week in sorted(counts):
        print("W%02d %d" % (week, counts[week]))


if __name__ == "__main__":
    main(sys.argv[1])
