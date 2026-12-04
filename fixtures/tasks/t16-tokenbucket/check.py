import sys; sys.path.insert(0, sys.argv[1])
from bucket import TokenBucket

class C:
    def __init__(self): self.t = 0.0
    def __call__(self): return self.t
    def advance(self, dt): self.t += dt

clk = C()
b = TokenBucket(5, 1.0, clk)
for _ in range(5): assert b.consume() is True
assert b.consume() is False
clk.advance(100.0)                   # idle: must cap at capacity, not overflow
for _ in range(5): assert b.consume() is True
assert b.consume() is False
clk.advance(2.0)                     # +2 tokens
assert b.consume(2) is True
assert b.consume() is False          # nothing left
b2 = TokenBucket(3, 2.0, clk)
clk.advance(1.0)
assert b2.consume(3) is True         # fresh bucket full regardless of clock
assert b2.consume() is False
