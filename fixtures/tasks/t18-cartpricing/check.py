import sys; sys.path.insert(0, sys.argv[1])
from cart import Cart, Item
from pricing import total_price
c = Cart()
assert total_price(c) == 0.0
c.add(Item("a", 10.0)); c.add(Item("b", 20.0, 2))
assert total_price(c) == 50.0                      # subtotal 50, no discount
c.add(Item("c", 40.0))                             # 3 types, subtotal 90 -> 10%
assert abs(total_price(c) - 81.0) < 1e-9
c2 = Cart()
c2.add(Item("x", 60.0)); c2.add(Item("y", 50.0))   # 2 types, subtotal 110 -> 5%
assert abs(total_price(c2) - 104.5) < 1e-9
c3 = Cart()
c3.add(Item("p", 200.0))                           # 1 type, >=100 -> 5%
assert abs(total_price(c3) - 190.0) < 1e-9
c4 = Cart()
c4.add(Item("m", 30.0)); c4.add(Item("n", 30.0)); c4.add(Item("o", 30.0))  # 3 types AND >=100 -> 10% only
assert abs(total_price(c4) - 81.0) < 1e-9
