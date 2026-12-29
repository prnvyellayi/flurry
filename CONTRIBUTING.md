# Contributing to Flurry

Flurry is open source under the MIT licence. Anyone can read the code, fork it and propose a change.

## How a change gets in

1. Fork the repository and make your change on a branch.
2. Run `make test` (it needs Xcode) and, for the board service, `python3 -m unittest discover -s tests` in `server/`.
3. Open a pull request against `main` and say what it changes and how you checked it.

Only the maintainer merges. `main` is protected: nobody outside can push to it, and a pull request needs the maintainer's approval.

## What a merge does not do

Merging to `main` publishes nothing by itself. The website and the board service are deployed by hand, and each app release is built and signed on the maintainer's Mac with a key that is not in this repository. A copy of Flurry only updates to a build signed with that key.

## Rules a change has to keep

These are what the product promises, and a pull request that breaks one will not be merged:

- Typed text never reaches disk, logs or the network. Only counts and timings are stored.
- Network code lives only in the `flurry-sync` target; the app starts it as a child process.
- The server refuses anything a day's totals should not carry.

`CLAUDE.md` has the full list, and `README.md` the layout of the code.

## Reporting a problem

Open an issue. `flurry feedback` prints a few lines about your install to paste in; they hold nothing about you or your typing.
