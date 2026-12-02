import sys; sys.path.insert(0, sys.argv[1])
from search import binary_search
assert binary_search([1,3,5,7,9],5)==2
assert binary_search([1,3,5],4)==-1
assert binary_search([],1)==-1
assert binary_search([2],2)==0
