import sys; sys.path.insert(0, sys.argv[1])
from text import is_palindrome
assert is_palindrome("A man, a plan, a canal: Panama") is True
assert is_palindrome("race a car") is False
assert is_palindrome("No lemon, no melon") is True
assert is_palindrome("") is True
