def is_sorted(xs):
    """
    Return True if the list `xs` is sorted in non‑decreasing (ascending) order.
    Empty or single‑element lists are considered sorted.
    """
    return all(xs[i] <= xs[i + 1] for i in range(len(xs) - 1))
