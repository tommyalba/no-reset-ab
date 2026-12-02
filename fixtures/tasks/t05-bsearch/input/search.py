def binary_search(arr, target):
    """
    Perform a binary search for `target` in a sorted list `arr`.

    Args:
        arr (list): A list of comparable items sorted in ascending order.
        target: The item to search for.

    Returns:
        int: The index of `target` in `arr` if found; otherwise -1.
    """
    left, right = 0, len(arr) - 1

    while left <= right:
        mid = (left + right) // 2
        mid_val = arr[mid]

        if mid_val == target:
            return mid
        elif mid_val < target:
            left = mid + 1
        else:
            right = mid - 1

    return -1
