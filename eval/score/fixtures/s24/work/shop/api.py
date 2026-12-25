from .labels import labels
from .orders import get_data
from .totals import total

HANDLERS = {"orders": get_data, "total": total, "labels": labels}


def call(name):
    return HANDLERS[name]()
