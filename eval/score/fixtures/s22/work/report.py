"""Print a short report about a file of sales: python3 report.py <file.csv>"""
import csv
import sys


def main(path):
    with open(path, newline="") as handle:
        rows = list(csv.DictReader(handle))
    amounts = [float(row["amount"]) for row in rows]
    print("Sales: %d" % len(amounts))
    print("Average: %.2f" % (sum(amounts) / len(amounts)))
    print("Biggest: %.2f" % max(amounts))


if __name__ == "__main__":
    main(sys.argv[1])
