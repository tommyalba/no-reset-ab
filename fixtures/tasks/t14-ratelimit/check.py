import sys; sys.path.insert(0, sys.argv[1])
from clock import FakeClock
from limiter import RateLimiter
clk = FakeClock()
r = RateLimiter(clk, 2, 10.0)
assert r.allow("a") is True
assert r.allow("a") is True
assert r.allow("a") is False          # 3rd within window
assert r.allow("b") is True           # independent key
clk.advance(10.0)                     # window boundary: old calls expire
assert r.allow("a") is True
clk.advance(5.0)
assert r.allow("a") is True
assert r.allow("a") is False
clk.advance(10.0)
assert r.allow("a") is True
