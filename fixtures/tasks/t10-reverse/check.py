import sys; sys.path.insert(0, sys.argv[1])
from rev import reverse_words
assert reverse_words("the cat sat")=="sat cat the"
assert reverse_words("hello")=="hello"
assert reverse_words("")==""
assert reverse_words("  a  b  ")=="b a"
