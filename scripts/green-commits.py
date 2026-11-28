#!/usr/bin/env python3
"""Prints the commit at which a build reads each product: its newest commit on main whose docs.yml run ended green.

A product's commit is that of its newest run that a push to main started, that is complete with the conclusion `success`
and whose commit main still holds. The script tests the event and the branch of each run itself, since the API drops a
query parameter it does not know, and it compares each green commit with main, since the list of runs keeps the runs of
commits that a rewrite of main dropped. Each read is one call of `gh api`, which holds the API's address and the token.

`--own FOLDER=COMMIT` hands the caller's product through at its own commit, and the script reads none of its runs. With
`--wait`, the script reads a product again every `--every` seconds, or after what is left of the wait where that is
shorter, while a run in progress stands above its newest green run, until it has slept `--wait` seconds in all, and then
passes over that run with a notice. After a wait, it compares each commit that it took before its last sleep with main
once more and stops where main no longer holds one. A product without a green run stops the script, or reads main with
`--or-main`. A failed read stops it either way.

On success the script prints one `folder=commit` line per product to its standard output, in the order of sources.toml
and all at once, and exits 0. A stop prints none of them and exits 1. Each other line goes to the error output, which is
the log of a workflow's job.
"""
import argparse
import json
import re
import subprocess
import sys
import time

from assemble import ROOT, command_parser, folder_pair, read_sources

USAGE = "green-commits.py [--own FOLDER=COMMIT] [--or-main] [--wait SECONDS] [--every SECONDS]"
WORKFLOW = "docs.yml"
BRANCH = "main"
# One page of runs. A product whose newest runs on that page hold no green one has no green run in reach.
REACH = 100
# A run that lacks one of these is an answer the script cannot read, which stops the build as a failed read does.
FIELDS = {"conclusion", "event", "head_branch", "head_sha", "id", "status"}
# The comparison's answers for a commit at main's head or below it.
HELD = ("ahead", "identical")


class Stop(Exception):
    """A stop of the build, with its one line."""


def gh(path: str) -> tuple[int, object]:
    """One GET of the API, as gh's exit status and the body read as JSON, or None for a body that does not read.

    gh writes the body of a refused read to its standard output too, which carries GitHub's status and message. Its
    error output stays the script's own, so the line of gh reaches the log as gh writes it.
    """
    try:
        done = subprocess.run(["gh", "api", "--method", "GET", path], stdout=subprocess.PIPE)
    # The call passes no working directory, so the missing file is gh or the interpreter that gh names.
    except FileNotFoundError:
        raise Stop("the GitHub CLI (gh) is not on the PATH, and the script reads the API through it") from None
    try:
        return done.returncode, json.loads(done.stdout)
    except ValueError:
        return done.returncode, None


def unreadable(repository: str, path: str, code: int) -> Stop:
    return Stop(f"{repository}: GET {path} gave no answer the script can read (gh exit {code})")


def failed(repository: str, path: str, code: int, body: object) -> Stop:
    """The stop for a read that gh ended with another exit status than 0. The status and the message come from the body
    of GitHub's answer, and a read that brought no such body, as after a lost connection, gets the line of an answer the
    script cannot read."""
    if isinstance(body, dict) and "status" in body and "message" in body:
        return Stop(f"{repository}: GET {path} failed with HTTP {body['status']}: {body['message']}")
    return unreadable(repository, path, code)


def read_runs(repository: str) -> list[dict]:
    """The newest runs of the product's workflow that a push to main started, the newest first."""
    path = f"repos/{repository}/actions/workflows/{WORKFLOW}/runs?branch={BRANCH}&event=push&per_page={REACH}"
    code, body = gh(path)
    if code != 0:
        raise failed(repository, path, code, body)
    runs = body.get("workflow_runs") if isinstance(body, dict) else None
    if not isinstance(runs, list) or not all(isinstance(run, dict) and FIELDS <= run.keys() for run in runs):
        raise unreadable(repository, path, code)
    return runs


def held(repository: str, commit: str) -> bool:
    """Whether main holds the commit."""
    path = f"repos/{repository}/compare/{commit}...{BRANCH}?per_page=1"
    code, body = gh(path)
    if code != 0:
        # The read of this repository's runs has passed, so the token reaches the repository, and a missing permission
        # answers 403. A 404 names a commit that the repository no longer holds, so main does not hold it either, and a
        # stop on it would hold back each build of each product for one lost commit.
        if isinstance(body, dict) and str(body.get("status")) == "404":
            return False
        raise failed(repository, path, code, body)
    status = body.get("status") if isinstance(body, dict) else None
    if not isinstance(status, str):
        raise unreadable(repository, path, code)
    return status in HELD


def weigh(repository: str, runs: list[dict], waits: bool) -> tuple[dict | None, bool, dict | None]:
    """The newest run that a push to main started, whether the walk stopped at a run in progress, which `waits` allows,
    and the newest run that passes the four tests, either run None where the runs hold none. The tests run in their
    order, so a commit is compared with main for a complete green run alone. Where `waits` holds, the caller reads the
    product again, so the walk ends at the first run in progress and compares no commit below it."""
    newest = None
    # An answer holds for this round of reads alone, so a rewrite of main during the wait shows in the next round.
    dropped: set[str] = set()
    for run in runs:
        if run["event"] != "push" or run["head_branch"] != BRANCH:
            continue
        if newest is None:
            newest = run
        if run["status"] != "completed":
            if waits:
                return newest, True, None
        elif run["conclusion"] == "success" and run["head_sha"] not in dropped:
            if held(repository, run["head_sha"]):
                return newest, False, run
            dropped.add(run["head_sha"])
    return newest, False, None


def passed_over(run: dict, slept: int) -> str:
    """Why the build reads another commit than that of a product's newest run."""
    if run["status"] != "completed":
        return f"is still {run['status']} after {slept} seconds"
    if run["conclusion"] != "success":
        return f"ended in {run['conclusion']}"
    return "is green on a commit that main no longer holds"


def say(line: str) -> None:
    # The lines of gh go to the same log between two of these, so each one has to be written before the next read.
    print(line, file=sys.stderr, flush=True)


def settle(
    folder: str, repository: str, runs: list[dict], newest: dict | None, green: dict | None, slept: int, or_main: bool
) -> str:
    """The commit the build reads for a product that waits no longer."""
    if green is None:
        among = f"no green run of {WORKFLOW} on {BRANCH} among the {len(runs)} newest"
        if not or_main:
            raise Stop(f"{repository}: {among}, so the deploy stops")
        say(f"::notice::{repository}: {among}, so the build reads {BRANCH}")
        return BRANCH
    commit = green["head_sha"]
    say(f"{folder}: {commit}, run {green['id']}")
    if newest is not green:
        say(f"::notice::{repository}: run {newest['id']} {passed_over(newest, slept)}, so the build reads {commit} of"
            f" run {green['id']}")
    return commit


def seconds(least: int):
    """A parser type for a whole number of seconds of `least` or more. With a pause of 0 between two reads, a run in
    progress would keep the script reading without an end."""

    def parse(value: str) -> int:
        try:
            number = int(value)
        except ValueError:
            raise argparse.ArgumentTypeError(f"{value!r} is no whole number") from None
        if number < least:
            raise argparse.ArgumentTypeError(f"{number} is below {least}")
        return number

    return parse


def own_pair(value: str) -> tuple[str, str]:
    """The argument of --own as its folder and its commit, a full commit id. The check behind the checkouts passes over
    main, the script's own value for a product without a green run, so the branch name main would build the head of main
    under the caller's commit. A line feed would write an assignment of its own to the step's output file and replace
    the script's line for a product in front of the caller's. The test stands here, since --checkout shares folder_pair
    and its path can hold a blank."""
    folder, commit = folder_pair(value, "COMMIT")
    if not re.fullmatch("[0-9a-f]{40}", commit):
        raise argparse.ArgumentTypeError(f"{value!r} is no FOLDER=COMMIT, since its commit is no full commit id")
    return folder, commit


def main(argv: list[str]) -> int:
    parser = command_parser("green-commits.py", USAGE, __doc__)
    parser.add_argument(
        "--own",
        type=own_pair,
        action="append",
        metavar="FOLDER=COMMIT",
        help="the caller's product, read at its own commit",
    )
    parser.add_argument(
        "--or-main", action="store_true", help="read a product without a green run at main, where the script stops"
    )
    parser.add_argument(
        "--wait",
        type=seconds(0),
        default=0,
        metavar="SECONDS",
        help="the seconds to sleep in all while a run is in progress, 0 by default",
    )
    parser.add_argument(
        "--every",
        type=seconds(1),
        default=10,
        metavar="SECONDS",
        help="the seconds between two reads of a product that waits, or what is left of the wait where that is"
        " shorter, 10 by default",
    )
    args = parser.parse_args(argv)
    if args.own and len(args.own) > 1:
        parser.error("--own: a run hands over one product, its own")
    own = args.own[0] if args.own else None
    try:
        sources = read_sources(ROOT)
    except ValueError as error:
        # A sources.toml that the reader refuses is a state of the source, so it ends the script as each stop does.
        say(f"::error::{error}")
        return 1
    if own and own[0] not in {source.folder for source in sources}:
        parser.error(f"--own: sources.toml names no folder {own[0]}")
    commits = {}
    pending = []
    for source in sources:
        if own and source.folder == own[0]:
            commits[source.folder] = own[1]
            say(f"{source.folder}: {own[1]}, the caller's commit")
        else:
            pending.append(source)
    slept = 0
    # A rewrite of main during a sleep shows in no later read of a product that settled before it. The last round
    # compared its own commits, and a product read at main has no commit to compare.
    before_sleep = []
    try:
        while pending:
            waiting, taken = [], []
            waits = slept < args.wait
            for source in pending:
                runs = read_runs(source.repository)
                newest, running, green = weigh(source.repository, runs, waits)
                if running:
                    waiting.append(source)
                    continue
                commits[source.folder] = settle(
                    source.folder, source.repository, runs, newest, green, slept, args.or_main
                )
                if green is not None:
                    taken.append(source)
            pending = waiting
            if pending:
                before_sleep += taken
                pause = min(args.every, args.wait - slept)
                time.sleep(pause)
                slept += pause
        for source in before_sleep:
            commit = commits[source.folder]
            if not held(source.repository, commit):
                raise Stop(f"{source.repository}: {BRANCH} no longer holds {commit}, which the script took"
                           " before its wait, so the deploy stops")
    except Stop as stop:
        say(f"::error::{stop}")
        return 1
    sys.stdout.write("".join(f"{source.folder}={commits[source.folder]}\n" for source in sources))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
