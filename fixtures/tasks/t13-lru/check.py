import sys; sys.path.insert(0, sys.argv[1])
from cache import LRUCache
c = LRUCache(2)
c.put(1, 1); c.put(2, 2)
assert c.get(1) == 1
c.put(3, 3)          # evicts 2 (1 was just used)
assert c.get(2) == -1
c.put(4, 4)          # evicts 1
assert c.get(1) == -1
assert c.get(3) == 3 and c.get(4) == 4
c.get(9)             # missing get must not disturb order
c.put(5, 5)          # evicts 3
assert c.get(3) == -1 and c.get(4) == 4
c2 = LRUCache(1)
c2.put(7, 7); c2.put(8, 8)
assert c2.get(7) == -1 and c2.get(8) == 8
