from .orders import get_data


def total():
    return sum(order["price"] for order in get_data())
