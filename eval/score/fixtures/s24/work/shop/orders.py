import json
import os


def get_data():
    """Every order in orders.json."""
    with open(os.path.join(os.path.dirname(__file__), "orders.json")) as handle:
        return json.load(handle)
