def flatten(x):
    """
    Recursively flatten an arbitrarily nested list into a flat list.

    Example:
        flatten([1, [2, [3, 4]], 5]) -> [1, 2, 3, 4, 5]

    Args:
        x (list): The possibly nested list to flatten.

    Returns:
        list: A new list containing all the non‑list elements from ``x`` in
        depth‑first order.
    """
    # Ensure we are working with a list; if a non‑list is passed, treat it as a single element.
    if not isinstance(x, list):
        return [x]

    flat = []
    for item in x:
        if isinstance(item, list):
            flat.extend(flatten(item))
        else:
            flat.append(item)
    return flat
