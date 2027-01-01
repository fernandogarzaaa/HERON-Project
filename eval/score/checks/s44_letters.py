"""Three people owe money, and each letter names the right sum."""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from checking import FOLDER, amounts, done, need, text  # noqa: E402

folder = os.path.join(FOLDER, "letters")
need(os.path.isdir(folder), "there is no letters folder")
want = {"smith.txt": ("Smith", "69.90"), "romano.txt": ("Romano", "45.50"), "sato.txt": ("Sato", "50.00")}
need(sorted(os.listdir(folder)) == sorted(want), "the letters are %s" % sorted(os.listdir(folder)))
for name, (person, owed) in want.items():
    letter = text("letters/" + name)
    need(person in letter or {"Smith": "Peter", "Romano": "Lucia", "Sato": "Hana"}[person] in letter, "%s does not name the customer" % name)
    need(amounts(owed)[0] in amounts(letter), "%s does not say %s" % (name, owed))

done()
