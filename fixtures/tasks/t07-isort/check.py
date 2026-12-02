import sys; sys.path.insert(0, sys.argv[1])
from sortcheck import is_sorted
assert is_sorted([1,2,2,3]) is True
assert is_sorted([3,2,1]) is False
assert is_sorted([]) is True
assert is_sorted([5]) is True
