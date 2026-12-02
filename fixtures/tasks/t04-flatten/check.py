import sys; sys.path.insert(0, sys.argv[1])
from nested import flatten
assert flatten([1,[2,[3,4]],5])==[1,2,3,4,5]
assert flatten([])==[]
assert flatten([1,2,3])==[1,2,3]
assert flatten([[[]]])==[]
