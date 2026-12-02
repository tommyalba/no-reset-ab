import sys; sys.path.insert(0, sys.argv[1])
from words import word_count
r=word_count("Hello, world! Hello.")
assert r=={"hello":2,"world":1}, r
assert word_count("")=={}
assert word_count("don't stop")=={"don't":1,"stop":1}
