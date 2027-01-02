def total(order):
    t = 0
    for i in order["items"]:
        q = i["qty"]
        if q < 0:
            q = 0
        p = i["price"]
        if i.get("kind") == "book":
            if q >= 3:
                t = t + q * p * 0.9
            else:
                t = t + q * p
        else:
            if i.get("kind") == "food":
                if q >= 10:
                    t = t + round(q * p * 0.95, 2)
                else:
                    t = t + q * p
            else:
                if q >= 3:
                    t = t + q * p * 0.9 if p > 20 else t + q * p
                else:
                    t = t + q * p
    d = 0
    if order.get("member"):
        if t > 100:
            d = d + 10
        else:
            d = d + 5
    c = order.get("coupon")
    if c == "SPRING":
        d = d + 15
    else:
        if c == "FIVER":
            if t >= 5:
                t = t - 5
        else:
            if c == "HALF" and not order.get("member"):
                d = d + 50
    if d > 40:
        d = 40
    t = t - t * d / 100
    if order.get("country") == "CH":
        t = t + 9
    else:
        if t < 50 and t > 0:
            t = t + 4.5
    if order.get("gift"):
        t = round(t) + 2
    return round(t, 2)
