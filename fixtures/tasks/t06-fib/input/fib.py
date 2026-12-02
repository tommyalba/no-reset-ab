def fib(n):
    """
    Return the n‑th Fibonacci number.

    The sequence is defined as:
        fib(0) = 0
        fib(1) = 1
        fib(k) = fib(k‑1) + fib(k‑2) for k >= 2

    This implementation uses an iterative approach, which runs in O(n) time
    and O(1) additional space. It comfortably handles values of ``n`` up to
    at least 1000 without hitting recursion limits or performance issues.

    Args:
        n (int): A non‑negative integer indicating which Fibonacci number to
                 compute.

    Returns:
        int: The n‑th Fibonacci number.

    Raises:
        ValueError: If ``n`` is negative.
    """
    if n < 0:
        raise ValueError("n must be a non‑negative integer")

    a, b = 0, 1
    for _ in range(n):
        a, b = b, a + b
    return a
