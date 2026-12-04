class Item:
    def __init__(self, name, price, qty=1):
        self.name = name
        self.price = price
        self.qty = qty

class Cart:
    def __init__(self):
        self.items = []
    def add(self, item):
        self.items.append(item)
