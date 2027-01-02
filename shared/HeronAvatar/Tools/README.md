# How the sculpted characters are made

`Companions/*.usdz` are the characters of the lake, the office, the look editor and visits. These scripts made the newer ones from
sculptures already in the project. They need Python 3.13 with `usd-core`, `numpy`, `pillow` and `scipy`, and run in `/tmp/uz`, with the
source models unzipped in `/tmp/uz/tx`.

1. `build.py`: gives a Practice Room sculpture arms, legs and separate coat, outfit and skin surfaces (fox, owl, frog, dragon, person).
2. `neck.py`: lifts the sculpted tie or bow tie off into a file of its own and mends the cloth under it, so a saved outfit decides.
   `tidy.py`: hands stray scraps of cloth back to the outfit, so a new colour reaches all of it.
   `hair.py`: closes the person's head and makes the six hairstyles, each in a file of its own.
3. `morph.py`: the dog and the rabbit from Cocoa, the cat from the fox. `robot.py`: the robot, built from hard surfaces.
4. `finish.py`: tidies the names (`Coat…`, `Outfit…`, `Skin…` can be dyed) and writes the file into `Companions`.
5. `weld.py`: stores each point once, so a character takes a third of the points on the graphics card. Run it on every new file.
6. `meas.py` and `table.py`: measure hats, collars, glasses, feet and hips for `CompanionCast.swift`.
7. `mouth.py`: sews a cord along the lips of the bear, the dog and the rabbit, so the cloth ends cleanly while they talk. Run it once per file.
8. `treats.py`: makes the food for feeding, whole and bitten, each in a file of its own (also needs `scikit-image` and `fast-simplification`).
   The lengths and bites it prints belong in `FeedingAct.swift`.
9. `slim.py`: makes a finished file smaller, here and in `shared/HeronVisit/Sources/HeronVisit/Assets3D`. Run it last. `mouth.py` needs the files from before this step.
