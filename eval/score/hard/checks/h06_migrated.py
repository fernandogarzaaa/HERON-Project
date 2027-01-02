"""customers_v2.json and rejected.json are what MIGRATION.md asks for."""
import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "checks"))
from checking import done, need, text  # noqa: E402

WANT = json.loads('{"v2": [{"id": 1, "email": "amira.haddad@example.com", "first_name": "Amira", "last_name": "Haddad", "phone": "+491705550101", "since": "2021-01-14", "updated": "2026-05-11", "tags": ["gold", "newsletter", "vip", "wholesale"], "spent_cents": 140000}, {"id": 2, "email": "ben.okoro@example.org", "first_name": "Ben", "last_name": "Okoro", "phone": null, "since": "2022-06-30", "updated": "2026-03-10", "tags": ["vip", "wholesale"], "spent_cents": 1200099}, {"id": 3, "email": "cher@example.com", "first_name": "Cher", "last_name": null, "phone": null, "since": "2025-12-01", "updated": "2025-12-09", "tags": ["newsletter"], "spent_cents": 0}, {"id": 4, "email": "jonas@weber.example", "first_name": "Jonas Maria", "last_name": "Weber", "phone": "+49305550142", "since": "2019-11-12", "updated": "2026-01-01", "tags": [], "spent_cents": 8990}, {"id": 5, "email": "li.na@example.net", "first_name": "Li", "last_name": "Na", "phone": "+861055501234", "since": "2023-02-28", "updated": "2025-10-31", "tags": ["vip"], "spent_cents": 0}], "rejected": [{"name": "No Mail", "email": "", "phone": "030 5550111", "since": "05/05/2020", "updated": "06/05/2020", "tags": ["lead"], "spent": "10,00"}, {"name": "Broken Address", "email": "broken.example.com", "phone": "0171 5550123", "since": "01/01/2024", "updated": "01/01/2024", "tags": [], "spent": "5,00"}]}')


def read(path):
    try:
        return json.loads(text(path))
    except ValueError as error:
        need(False, "%s is not JSON: %s" % (path, error))


new = read("customers_v2.json")
need(isinstance(new, list) and all(isinstance(r, dict) for r in new), "customers_v2.json is not a list of records")
need(len(new) == len(WANT["v2"]), "customers_v2.json has %d customers, not %d" % (len(new), len(WANT["v2"])))
for got, want in zip(new, WANT["v2"]):
    need(set(got) == set(want), "customer %s has the keys %s" % (want["email"], sorted(got)))
    for key in want:
        need(got[key] == want[key] and type(got[key]) is type(want[key]), "%s of %s is %r, not %r" % (key, want["email"], got[key], want[key]))
need(read("rejected.json") == WANT["rejected"], "rejected.json is not the two records without a usable email, unchanged")
old = json.loads(text("customers_v1.json"))
need(len(old) == 10, "customers_v1.json was changed")
done()
