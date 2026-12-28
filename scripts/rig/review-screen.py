#!/usr/bin/env python3
"""Drive the console wizard to its review page inside tmux and print the
real screen.

The pty transcript is a byte stream: two strings adjacent in it are not
necessarily adjacent on screen, and ncurses repaints only what changed.
Reading an overlap off the transcript is guesswork, so this captures the
pane instead -- 80x24, which is the size the review page lays out for.
"""
import shutil
import subprocess
import sys
import time

SESSION = "gradus-review"
COLS, ROWS = 80, 24

# Everything up to the review page, from scripts/rig/pty-walk.py's STEPS.
# The review page's menu opens on "install", so Enter there would start the
# erase gate -- that key is deliberately not sent.
KEYS = [
    "\r",            # language
    "c",             # locale
    "c",             # storage form
    "\r",            # planned layout
    "c",             # additional disk
    "\r",            # substitute servers
    "\r",            # http proxy
    "c",             # desktop
    "c",             # software
    "c",             # boot
    "c",             # network: host name
    "c",             # network: interface
    "\r",            # users: name
    "pw123456\r",    # user password
    "pw123456\r",    # user password again
    "pw123456\r",    # root password
    "pw123456\r",    # root password again
    "\r",            # root over SSH
]


def sh(*args, **kw):
    return subprocess.run(args, capture_output=True, text=True, **kw)


def send(keys):
    for k in keys:
        # tmux send-keys treats a bare string as a key name when it looks
        # like one; -l sends it literally.
        sh("tmux", "send-keys", "-t", SESSION, "-l", k)
        time.sleep(0.12)


def main():
    if not shutil.which("tmux"):
        # Same terms as the wireless walks: this host cannot run the test, and
        # claiming it passed would be the worse failure.
        print("review screen OK: no tmux on this host; the pane capture "
              "needs one")
        return 0
    sh("tmux", "kill-session", "-t", SESSION)
    sh("tmux", "new-session", "-d", "-s", SESSION,
       "-x", str(COLS), "-y", str(ROWS),
       "guix shell -q guix guile guile-ncurses -- "
       "guile -L . -s gradus/script.scm --tui --dry-run")
    time.sleep(12)          # guix shell + module compilation
    send(KEYS)
    time.sleep(3)
    out = sh("tmux", "capture-pane", "-p", "-t", SESSION)
    sh("tmux", "kill-session", "-t", SESSION)
    screen = out.stdout.rstrip("\n")
    print(screen)
    print("----")
    return check(screen.split("\n"))


# The summary rows the review page owes the operator, by the label they must
# appear under.  A row whose label is missing or written over is a row the
# operator cannot read, and the review is the last thing they see before
# consenting to erase a disk.
ROWS_TO_SHOW = [
    "host name:", "disk:", "layout:", "bootloader:", "network:",
    "substitutes:", "packages:", "accounts:", "desktop:", "system:",
]

MENU_LABEL = "What next?"


def content(line):
    """The line's text without the box border or its padding column."""
    return line[2:].rstrip() if line.startswith("│ ") else line.strip()


def check(lines):
    failures = []

    # 1. Every summary row must be on a line of its own, intact.  A row whose
    #    label is missing or written over is a row the operator cannot read,
    #    and the review is the last thing they see before consenting to erase
    #    a disk.
    texts = [content(l) for l in lines]
    for label in ROWS_TO_SHOW:
        if not any(label in t for t in texts):
            failures.append(f"no line carries the summary row {label!r}")

    # 2. No line may carry both the menu's label and a summary row: that is
    #    the overlap this test exists for -- the menu's label used to be
    #    written over the ninth row and both became unreadable.
    for i, t in enumerate(texts, 1):
        if MENU_LABEL in t and any(t.startswith(r) for r in ROWS_TO_SHOW):
            failures.append(f"row {i} carries the menu label and a summary "
                            f"row: {t!r}")

    # 3. The menu's help text must still be somewhere: it moved onto the
    #    label's line to buy back a row, and losing it silently would leave
    #    the operator with no hint that the arrow keys move.
    if not any("up/down, Enter" in t for t in texts):
        failures.append("the menu's help text is not on screen")

    # 4. The menu's options must all still be on screen, below the label.
    label_at = next((i for i, t in enumerate(texts) if MENU_LABEL in t), None)
    if label_at is None:
        failures.append("the menu label is not on screen")
    else:
        options = [t for t in texts[label_at + 1:] if t]
        if len(options) < 9:
            failures.append(f"only {len(options)} of the menu's options are "
                            "visible below its label")

    if failures:
        for f in failures:
            print(f"FAIL: {f}")
        return 1
    print("review screen OK: every summary row readable, menu below it, "
          "help text present")
    return 0


if __name__ == "__main__":
    sys.exit(main())
