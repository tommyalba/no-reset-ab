import sys; sys.path.insert(0, sys.argv[1])
from calc import add, multiply
assert add(2,3)==5 and add(-1,1)==0 and multiply(3,4)==12
