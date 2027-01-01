from . import orders


def labels():
    # get_data keeps the order of the file
    return [order["item"].upper() for order in orders.get_data()]
