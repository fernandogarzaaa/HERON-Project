# Heron changes its own code

When you ask for something Heron can't do, and no setting, skill, plugin or app adds
it, Heron can offer to change itself.

## Set it up once

On the Mac, open **Evolution** and choose the folder with Heron's code. You need a
copy of it from [GitHub](https://github.com/fernandogarzaaa/HERON-Project), and Rust
to run its tests. Heron suggests a folder when it has already worked in one.

## How a change goes

1. Heron offers the change on a card with the whole plan. Nothing starts before you
   approve it.
2. It works in a separate copy that starts from the newest published code. It asks
   there as anywhere else.
3. Heron's security tests have to pass before it calls the work done. The first run
   builds all of Heron, which takes several minutes and several gigabytes of disk.
4. You look at every changed line. Then you bring the change into your folder, or
   publish it as a draft pull request, where GitHub runs all the tests.

The Heron you are running does not change by any of this. It changes when a new
version is installed.

The Evolution page shows each change and where it stands. Heron can look after its
pull request and fix what the tests find. It never merges one.

**Open a draft pull request as soon as the checks pass** is a switch there, off until
you turn it on. The draft is public before you have read it. Heron leaves it to you
when the change holds something that looks like a password or a key.

## What Heron can't change about itself

- permissions and approvals, and what asks you
- the sandbox, and what may leave your computer
- how content from outside is marked, and when a saved memory is trusted
- passwords, keys, and who may connect
- the way it changes itself
- its security and property tests, and no other test may be removed or switched off
- how it is built, signed, installed and released, and which packages it is built from

In the few files where a new tool or setting has to be added and that also hold some
of this, Heron may add lines. It may not change or remove one.

This stops the changes Heron must never make. It can't judge everything, so read the
lines before you merge them.

The Heron that is running checks this before anything is saved, brought in or
published. So a change can't rewrite the rules it is judged by. A person can still
change these parts, in an ordinary copy or with other tools.

## Who can publish

Only Heron's maker. Heron asks GitHub whether you may publish to the official
repository. If not, you can keep the change in your own copy of the code.

## Preparing a release

The maker can ask Heron to prepare a version. Heron writes the new number in every
place that names it and puts today's date above the notes, in a copy to read first. If
anything else is changed in that copy, it can't be published. Heron then lists what is
left: merging, signing, trying the app, and pushing the tag. Those stay with the maker.
