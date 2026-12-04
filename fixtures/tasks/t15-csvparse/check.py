import sys; sys.path.insert(0, sys.argv[1])
from parse import parse_rows
assert parse_rows("") == []
assert parse_rows("a,b,c\n1,2,3\n") == [["a","b","c"],["1","2","3"]]
assert parse_rows('name,note\n"Doe, John","said ""hi"""\n') == [["name","note"],["Doe, John",'said "hi"']]
assert parse_rows('x,"line1\nline2",z\n') == [["x","line1\nline2","z"]]
assert parse_rows("a,b\n") == [["a","b"]]
try:
    parse_rows('a,"unterminated')
    assert False, "expected ValueError"
except ValueError:
    pass
