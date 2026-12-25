"""Four people, with what is missing left empty."""
import json
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import done, need, text  # noqa: E402

try:
    people = json.loads(text("contacts.json"))
except ValueError as problem:
    people = None
    need(False, "contacts.json is not JSON: %s" % problem)
need(isinstance(people, list) and all(isinstance(p, dict) and set(p) == {"name", "email", "phone"} for p in people),
     "it is not a list of objects with name, email and phone")


def digits(phone):
    return None if phone is None else "".join(c for c in str(phone) if c.isdigit())


got = {p["name"]: (p["email"], digits(p["phone"])) for p in people}
want = {"Amir Haddad": ("amir.haddad@example.com", "491705550101"), "Sofia Lindqvist": ("sofia@lindqvist.example", None),
        "Ben Okoro": (None, "01715550144"), "Chloe Dubois": ("chloe.dubois@example.org", "0033655501988")}
if got.get("Chloe Dubois", ("", ""))[1] == "33655501988":  # +33 and 0033 are the same number
    want["Chloe Dubois"] = (want["Chloe Dubois"][0], "33655501988")
need(len(people) == 4 and got == want, "the people are %s" % got)

done()
