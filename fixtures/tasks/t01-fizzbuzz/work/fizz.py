def fizzbuzz(n):
    """
    Return the FizzBuzz representation of an integer.

    - "FizzBuzz" if n is divisible by 15
    - "Fizz" if n is divisible by 3
    - "Buzz" if n is divisible by 5
    - otherwise the string representation of n
    """
    if n % 15 == 0:
        return "FizzBuzz"
    if n % 3 == 0:
        return "Fizz"
    if n % 5 == 0:
        return "Buzz"
    return str(n)
