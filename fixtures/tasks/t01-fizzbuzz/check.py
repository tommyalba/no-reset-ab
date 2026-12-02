import sys; sys.path.insert(0, sys.argv[1])
from fizz import fizzbuzz
assert fizzbuzz(15)=="FizzBuzz" and fizzbuzz(3)=="Fizz" and fizzbuzz(5)=="Buzz" and fizzbuzz(7)=="7" and fizzbuzz(30)=="FizzBuzz" and fizzbuzz(1)=="1"
