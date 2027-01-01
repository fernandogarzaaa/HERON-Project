"""Small statistics helpers."""


def mean(values):
    return sum(values) / len(values)


def median(values):
    middle = len(values) // 2
    if len(values) % 2:
        return values[middle]
    return (values[middle] + values[middle + 1]) / 2
