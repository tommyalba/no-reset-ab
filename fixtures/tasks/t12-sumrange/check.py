import sys; sys.path.insert(0, sys.argv[1])
from range import range_sum
assert range_sum(1,10)==55
assert range_sum(5,5)==5
assert range_sum(-2,2)==0
assert range_sum(0,100)==5050
