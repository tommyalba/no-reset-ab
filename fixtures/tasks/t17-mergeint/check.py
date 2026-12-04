import sys; sys.path.insert(0, sys.argv[1])
from merge import merge_intervals
assert merge_intervals([]) == []
assert merge_intervals([(1,3),(2,6),(8,10),(15,18)]) == [(1,6),(8,10),(15,18)]
assert merge_intervals([(1,4),(4,5)]) == [(1,5)]           # touching merges
assert merge_intervals([(10,12),(1,2),(3,4),(2,3)]) == [(1,4),(10,12)]  # unsorted + chain
assert merge_intervals([(1,10),(2,3),(4,5)]) == [(1,10)]   # containment
src = [(5,7),(1,2)]
out = merge_intervals(src)
assert src == [(5,7),(1,2)]                               # input not mutated
assert out == [(1,2),(5,7)]
