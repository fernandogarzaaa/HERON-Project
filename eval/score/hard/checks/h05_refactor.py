"""pricing.total returns what it always did, and no function is longer than 15 lines."""
import ast
import os
import random
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "checks"))
from checking import done, need, text, value  # noqa: E402


def before(order):
    t = 0
    for i in order["items"]:
        q = max(i["qty"], 0)
        p = i["price"]
        kind = i.get("kind")
        if kind == "book":
            t = t + q * p * 0.9 if q >= 3 else t + q * p
        elif kind == "food":
            t = t + round(q * p * 0.95, 2) if q >= 10 else t + q * p
        else:
            t = t + q * p * 0.9 if q >= 3 and p > 20 else t + q * p
    d = 0
    if order.get("member"):
        d += 10 if t > 100 else 5
    c = order.get("coupon")
    if c == "SPRING":
        d += 15
    elif c == "FIVER":
        if t >= 5:
            t -= 5
    elif c == "HALF" and not order.get("member"):
        d += 50
    d = min(d, 40)
    t = t - t * d / 100
    if order.get("country") == "CH":
        t += 9
    elif 0 < t < 50:
        t += 4.5
    if order.get("gift"):
        t = round(t) + 2
    return round(t, 2)


source = text("pricing.py")
try:
    tree = ast.parse(source)
except SyntaxError as error:
    need(False, "pricing.py does not parse: %s" % error)
for node in ast.walk(tree):
    if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef, ast.Lambda)):
        length = node.end_lineno - node.lineno + 1
        need(length <= 15, "%s is %d lines long" % (getattr(node, "name", "a lambda"), length))
need(any(isinstance(n, ast.FunctionDef) and n.name == "total" for n in tree.body), "there is no function total")

MAKE = """
import random
rnd = random.Random(20270102)
orders = []
for _ in range(1500):
    items = []
    for _ in range(rnd.randint(0, 4)):
        item = {"qty": rnd.choice([-1, 0, 1, 2, 3, 4, 9, 10, 12]), "price": rnd.choice([0.99, 1.25, 4.5, 19.99, 20, 20.01, 35, 120])}
        kind = rnd.choice(["book", "food", "toy", None, "absent"])
        if kind != "absent":
            item["kind"] = kind
        items.append(item)
    order = {"items": items}
    for key, choices in (("member", [True, False, None]), ("coupon", ["SPRING", "FIVER", "HALF", "spring", None, "OTHER"]),
                         ("country", ["CH", "DE", None]), ("gift", [True, False])):
        pick = rnd.choice(choices + ["absent"])
        if pick != "absent":
            order[key] = pick
    orders.append(order)
"""
scope = {}
exec(MAKE, scope)
orders = scope["orders"]
got = value(MAKE + "import copy, json\nfrom pricing import total\nprint(json.dumps([total(copy.deepcopy(o)) for o in orders]))")
import json  # noqa: E402

got = json.loads(got)
for order, now in zip(orders, got):
    want = before(order)
    need(now == want, "total(%r) is now %r, it was %r" % (order, now, want))
done()
