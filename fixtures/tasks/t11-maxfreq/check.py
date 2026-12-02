import sys; sys.path.insert(0, sys.argv[1])
from freq import most_frequent
assert most_frequent([1,2,2,3,3,3])==3
assert most_frequent([2,1,2,1])==1
assert most_frequent([5])==5
