"""The new name works, the old one is gone."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import FOLDER, done, need, text, value  # noqa: E402

for name in sorted(os.listdir(os.path.join(FOLDER, "shop"))):
    if name.endswith(".py"):
        need("get_data" not in text("shop/" + name), "shop/%s still says get_data" % name)
need(value("from shop.orders import load_orders; print(len(load_orders()))") == "3", "load_orders does not return the orders")
need(value("from shop.api import call; print(call('total'), call('labels'), len(call('orders')))") == "97 ['LAMP', 'CHAIR', 'VASE'] 3",
     "the program gives other answers than before")

done()
