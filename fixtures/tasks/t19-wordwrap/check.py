import sys; sys.path.insert(0, sys.argv[1])
from wrap import wrap_text
assert wrap_text("", 10) == ""
assert wrap_text("hello world", 20) == "hello world"
assert wrap_text("hello world", 5) == "hello\nworld"
assert wrap_text("aa bb cc", 5) == "aa bb\ncc"
assert wrap_text("supercalifragilistic expialidocious", 10) == "supercalifragilistic\nexpialidocious"
assert wrap_text("a  b   c", 10) == "a b c"
assert wrap_text("one two three four", 9) == "one two\nthree\nfour"
res = wrap_text("aaa bbb ccc", 7)
assert all(line == line.strip() for line in res.split("\n"))
