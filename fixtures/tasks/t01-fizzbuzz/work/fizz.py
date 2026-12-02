def fizzbuzz(n):
    """
    Return the FizzBuzz representation of the integer n.

    - "FizzBuzz" if n is divisible by both 3 and 5 (i.e., 15)
    - "Fizz" if n is divisible only by 3
    - "Buzz" if n is divisible only by 5
    - otherwise the string representation of n
    """
    if n % 15 == 0:
        return "FizzBuzz"
    if n % 3 == 0:
        return "Fizz"
    if n % 5 == 0:
        return "Buzz"
    return str(n)
