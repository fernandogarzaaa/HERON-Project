def merge(intervals, gap=0):
    """Merge intervals that overlap or lie at most `gap` apart.

    `intervals` is a list of [start, end] lists or (start, end) tuples, in any order, with
    start <= end. Two intervals belong together when the later one starts no more than `gap`
    after the earlier one ends, so with gap=0 [1, 2] and [2, 3] become [1, 3].
    Returns a new list of [start, end] lists sorted by start. The list passed in is not changed.
    """
    intervals.sort()
    out = []
    for start, end in intervals:
        if out and start - out[-1][1] < gap:
            out[-1][1] = end
        else:
            out.append([start, end])
    return out
