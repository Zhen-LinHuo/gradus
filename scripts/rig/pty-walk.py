#!/usr/bin/env python3
"""Walk the console wizard under a pty and assert the page sequence.

The wizard runs in validation mode (--tui --dry-run): every page renders,
every check runs, and the final step prints the plan without writing
anything, so the walk exercises the real interface on the real host with no
risk to any disk.

    pty-walk.py            # from the repository root

Exit 0 when every page is reached in order; on the first mismatch the screen
seen so far is printed to stderr.
"""
import os
import pty
import select
import signal
import sys
import time

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

# (markers that say this page is up, keys to send when it is)
STEPS = [
    (["Gradus"], "\r"),                       # language: English is the default
    (["Keyboard layout"], "c"),               # locale form: accept
    (["Root filesystem", "Target disk"], "c"),  # storage form: accept defaults
    (["Planned layout"], "\r"),               # plan: use it
    (["Additional disk"], "c"),                # extra disks: none by default
    (["Substitute servers"], "\r"),           # source: accept the list
    (["HTTP proxy"], "\r"),                   # source: no proxy; the page continues
    (["Desktop environment"], "c"),            # desktop: no environment, headless
    (["Software"], "c"),                   # software: accept
    (["Boot loader"], "c"),                   # boot: accept
    (["Host name"], "c"),                     # network: accept
    (["Interface:"], "c"),                    # network: the connection on it
    (["User name"], "\r"),                    # users: accept the default name
    (["password"], "pw123456\r" * 4),         # user x2, root x2
    (["Root login over SSH"], "\r"),          # root over SSH: disabled
    (["What next?"], "\r"),                   # review: install
    (["Every partition"], "2\r"),             # gate 1: yes, erase (default is no)
    (["dry run: nothing was written"], None),  # validation mode did its work
]

# The secrets the walks type.  Each is asserted never to reach the console
# output, because a secret field that echoes is a secret field that a serial
# transcript records (docs/pages.md, controls).
PSK_PASSPHRASE = "A1b2c3d4e5"
EAP_IDENTITY = "alice"
EAP_ANONYMOUS = "anon@example.org"
EAP_PASSWORD = "EapPass123"


def interfaces():
    """The interfaces the wizard offers, in the order its menu lists them."""
    return sorted(name for name in os.listdir("/sys/class/net")
                  if name not in ("lo",)
                  and not name.startswith(("veth", "tap", "dummy")))


def wireless_interface():
    """The first wireless interface this host has, or None."""
    for name in interfaces():
        if os.path.exists(f"/sys/class/net/{name}/wireless"):
            return name
    return None


def wireless_steps(name, security="wpa-psk"):
    """The same page sequence, with the connection pages answered for NAME.

    The interface menu is walked with `j` rather than jumped to, because the
    menu is a list of interfaces and the walk must exercise the real
    selection.  The wireless page then takes security, SSID and passphrase.

    SECURITY picks which connection is built: `wpa-psk` fills the passphrase
    row, `wpa-eap` leaves it — under EAP that row is a note pointing at the
    802.1X form that follows — and walks that form instead.  Both end on the
    same Continue, so the pages after the network page are shared.
    """
    rows = interfaces()
    down = "j" * rows.index(name)
    out = []
    for markers, keys in STEPS:
        if markers != ["Interface:"]:
            out.append((markers, keys))
            continue
        # The wired step accepts the first interface.  The wireless walk
        # opens the interface menu (Enter on the row), moves to NAME inside
        # the menu, and accepts there; the form then comes back with that
        # interface chosen, and Continue closes it.
        out.append((["Interface:"], "\r"))          # open the interface menu
        out.append((["Interface"], down + "\r"))    # pick NAME inside it
        out.append((["Continue"], "c"))             # leave the connection page
        out.append((["Wireless security"], "\r"))   # open the security menu
        # `choose` takes a digit as the option's one-based number, so 2 is
        # wpa-psk and 3 is wpa-eap — the order of the menu in tui.scm.
        out.append((["Security", security],
                    "3\r" if security == "wpa-eap" else "2\r"))
        out.append((["Wireless security"], "c"))    # accept the page
        # The wireless form: every field is a row of the form, so each one is
        # opened with Enter, edited, and the form returns; then `c' accepts.
        out.append((["Wireless SSID"], "\r"))
        out.append((["Type a value"], "ExampleNet\r"))
        if security == "wpa-eap":
            out.append((["Keep credentials"], "c"))
            out.extend(EAP_STEPS)
        else:
            out.append((["Passphrase"], "j\r"))  # move to the next row, open it
            out.append((["not shown"], PSK_PASSPHRASE + "\r"))
            out.append((["Keep credentials"], "c"))   # accept page: remember = no
    return out


# The 802.1X form, in the order tui.scm declares it: EAP method, inner
# method, identity, anonymous identity, password, client certificate, CA
# certificate, Continue.  Two of the first four are menus whose default is
# already the value the walk wants, so Enter accepts them where it opens them.
#
# On a form, a digit jumps straight to that row (`1' is row zero), which is
# how each field below is selected; Enter then opens it.  The markers are
# chosen so no editor screen can satisfy the next step's wait: the form's
# own redraw carries every row label, an open menu carries the `choose'
# hint, and the two editors carry their own prompt text.
EAP_STEPS = [
    (["802.1X"], "\r"),                     # open EAP method (row 1)
    (["(up/down, Enter"], "\r"),            # accept the default PEAP
    (["Inner method"], "2\r"),              # jump to row 2, open it
    (["(up/down, Enter"], "\r"),            # accept the default MSCHAPv2
    (["Identity"], "3\r"),                  # row 3
    (["Type a value"], EAP_IDENTITY + "\r"),
    (["Anonymous identity"], "4\r"),        # row 4
    (["Type a value"], EAP_ANONYMOUS + "\r"),
    (["Password"], "5\r"),                  # row 5, a secret field
    (["not shown"], EAP_PASSWORD + "\r"),
    (["Continue"], "c"),                    # accept the 802.1X page
]


def spawn():
    pid, fd = pty.fork()
    if pid == 0:
        os.chdir(REPO)
        os.environ["TERM"] = "linux"
        os.execvp("guix", ["guix", "shell", "-q", "guix", "guile",
                           "guile-ncurses", "--", "guile", "-L", ".", "-s",
                           "gradus/script.scm", "--tui", "--dry-run"])
    return pid, fd


def read_until(fd, markers, timeout):
    """Read until one of MARKERS appears or TIMEOUT passes.  Returns
    (matched marker or None, buffer)."""
    end = time.time() + timeout
    buf = b""
    while time.time() < end:
        ready, _, _ = select.select([fd], [], [], 0.5)
        if ready:
            try:
                data = os.read(fd, 65536)
            except OSError:
                break
            if not data:
                break
            buf += data
            for m in markers:
                if m.encode() in buf:
                    return m, buf
    return None, buf


def main():
    steps = STEPS
    # `security` is the value wireless_steps takes, so the walk and the
    # assertions read the same string: passing "eap" where the walker tests
    # for "wpa-eap" silently runs the wpa-psk walk instead, which is exactly
    # how a green EAP run once proved nothing.
    security = None
    if "--wireless" in sys.argv or "--eap" in sys.argv:
        name = wireless_interface()
        if name is None:
            print("walkthrough OK: no wireless interface on this host; "
                  "the wireless page needs one")
            return 0
        security = "wpa-eap" if "--eap" in sys.argv else "wpa-psk"
        steps = wireless_steps(name, security)
    pid, fd = spawn()
    seen = b""
    for i, (markers, keys) in enumerate(steps):
        hit, buf = read_until(fd, markers, 90 if i == 0 else 45)
        seen += buf
        if hit is None:
            sys.stderr.write(f"step {i}: none of {markers} appeared; saw:\n")
            sys.stderr.write(buf.decode("utf-8", "replace") + "\n")
            os.kill(pid, signal.SIGKILL)
            return 1
        if keys:
            for ch in keys:
                os.write(fd, ch.encode())
                time.sleep(0.05)
    os.waitpid(pid, 0)
    # What the console front end owes the install engine is a plan: the pages
    # are one half of an install, and the engine that carries a plan out is
    # proven separately.  A walkthrough that reaches the last page but prints
    # no plan has not handed anything over.
    text = seen.decode("utf-8", "replace")
    if "-> /" not in text:
        sys.stderr.write("FAIL: the console front end printed no plan\n")
        sys.stderr.write(text[-800:] + "\n")
        return 1
    # Validation mode ends by printing the plan and saying nothing was
    # written.  It used to end by raising inside the wizard loop -- page-review
    # returns the symbol 'quit, the next iteration read it as a wizard record
    # and `cadr' threw -- so a run that had succeeded reported
    # `page error at review: wrong-type-arg' on the way out.  The plan still
    # printed and the exit status was still 0, which is why nothing else
    # caught it: the error was noise on a success, and noise on a success is
    # how a real error later gets ignored.
    if "page error at" in text:
        sys.stderr.write("FAIL: the wizard reported a page error\n")
        sys.stderr.write(text[-800:] + "\n")
        return 1
    # The plan lists file systems and nothing else, so the connection has to
    # be asserted where it is actually shown — the form rows.  `Security:
    # wpa-eap' is the row the security page comes back with; the menu's own
    # option list also prints `wpa-eap', which is why a bare substring test
    # proves nothing.
    if security is not None and "wireless" not in text.lower():
        sys.stderr.write("FAIL: the plan does not name a wireless connection\n")
        sys.stderr.write(text[-800:] + "\n")
        return 1
    if security == "wpa-eap":
        for shown in ("Security: wpa-eap", "Identity: " + EAP_IDENTITY,
                      "Anonymous identity: " + EAP_ANONYMOUS):
            if shown not in text:
                sys.stderr.write(f"FAIL: the console never showed {shown!r}\n")
                sys.stderr.write(text[-800:] + "\n")
                return 1
        # The password row must be stars: a secret field that renders its
        # value is a secret field a serial transcript records.
        if "Password: " + "*" not in text:
            sys.stderr.write("FAIL: the EAP password row was not masked\n")
            sys.stderr.write(text[-800:] + "\n")
            return 1
    # Every secret the walk typed, asserted absent from everything the
    # console produced — the form masks them, so a leak is a regression in
    # the mask rather than in the plan.
    for secret in (PSK_PASSPHRASE, EAP_PASSWORD):
        if secret in text:
            sys.stderr.write(f"FAIL: the secret {secret!r} appears in the "
                             "console output\n")
            return 1
    print("walkthrough OK: all pages reached, a plan printed, nothing written")
    return 0


if __name__ == "__main__":
    sys.exit(main())
