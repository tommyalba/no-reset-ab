def is_palindrome(s):
    """
    Return True if the given string `s` is a palindrome, ignoring case and
    non‑alphanumeric characters.

    Examples
    --------
    >>> is_palindrome("A man, a plan, a canal: Panama")
    True
    >>> is_palindrome("racecar")
    True
    >>> is_palindrome("hello")
    False
    """
    # Keep only alphanumeric characters and convert them to lower case
    cleaned = ''.join(ch.lower() for ch in s if ch.isalnum())
    # A string is a palindrome if it reads the same forwards and backwards
    return cleaned == cleaned[::-1]
