import sys; sys.path.insert(0, sys.argv[1])
from fib import fib
assert fib(0)==0 and fib(1)==1 and fib(10)==55 and fib(20)==6765
assert fib(1000)>0
