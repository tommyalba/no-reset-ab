import time

class TokenBucket:
    """capacity tokens, refilled at `rate` tokens/sec, now()-injectable."""
    def __init__(self, capacity, rate, clock=time.monotonic):
        self.capacity = capacity
        self.rate = rate
        self.clock = clock
        self.tokens = capacity
        self.last = clock()

    def _refill(self):
        now = self.clock()
        # BUG CANDIDATE: refill amount
        self.tokens += (now - self.last) * self.rate
        self.last = now
        # BUG CANDIDATE: no cap enforcement

    def consume(self, n=1):
        self._refill()
        if self.tokens >= n:
            self.tokens -= n
            return True
        return False
