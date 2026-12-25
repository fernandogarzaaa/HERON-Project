"""Count the lines, words and characters of a file: python3 wordcount.py <file>"""
import sys


def count(text):
    return len(text.splitlines()), len(text.split()), len(text)


def main(argv):
    if len(argv) != 1:
        print("usage: wordcount.py <file>", file=sys.stderr)
        return 2
    with open(argv[0], encoding="utf-8") as handle:
        lines, words, characters = count(handle.read())
    print("%d lines, %d words, %d characters" % (lines, words, characters))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
