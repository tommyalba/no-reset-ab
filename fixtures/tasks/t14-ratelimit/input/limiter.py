# RateLimiter(clock, limit, window_seconds)
# allow(key) -> bool per spec in prompt.txt. Uses clock.now() for time.
class RateLimiter:
    def __init__(self, clock, limit, window):
        self.clock = clock
        self.limit = limit
        self.window = window
        # TODO: implement

    def allow(self, key):
        # TODO
        return True
