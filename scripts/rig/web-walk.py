#!/usr/bin/env python3
"""Start the installer the way a person does — a bare `gradus` — and walk
the web front end over real sockets.

Derived from docs/webui.md: the loopback listener asks nothing, the LAN one
asks for the pairing code printed beside its address, and the console
prints an address, a code and a certificate fingerprint together.

    web-walk.py            # from the repository root

The console output is the contract here: if the three lines do not appear,
the operator has nothing to hold against the browser, so the walk fails
rather than guessing at a port.
"""

import os
import re
import signal
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.request
from urllib.parse import urlparse

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
START_DEADLINE = 45

failures = []


def check(label, ok, detail=""):
    if ok:
        print(f"PASS: {label}")
    else:
        print(f"FAIL: {label}" + (f" — {detail}" if detail else ""))
        failures.append(label)


def spawn():
    return subprocess.Popen(
        ["guix", "shell", "-q", "guix", "guile", "gnutls", "--",
         "guile", "-L", ".", "-s", "gradus/script.scm"],
        cwd=REPO,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        # Its own session: killing this must take the guile it spawned with
        # it, or the orphan keeps the ports and answers the next run's
        # requests with the previous run's code.
        start_new_session=True,
    )


def stop(process):
    """Kill the whole group this walk started, then reap it."""
    try:
        os.killpg(os.getpgid(process.pid), signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        process.kill()
    process.wait()


def collect(process, deadline):
    """Read console lines until every wanted pattern has shown up."""
    wanted = {
        "url": re.compile(r"Web UI(?: \(LAN\))?:\s+(\S+)"),
        "code": re.compile(r"pairing code:\s+(\S+)"),
        "fingerprint": re.compile(r"certificate SHA-256:\s+([0-9a-f]{64})"),
    }
    found = {}
    buffered = []
    while time.time() < deadline and len(found) < len(wanted):
        line = process.stdout.readline()
        if not line:
            break
        buffered.append(line.rstrip("\n"))
        for key, pattern in wanted.items():
            match = pattern.search(line)
            if not match:
                continue
            if key == "url":
                # Both listeners print one; keep them apart below.
                found.setdefault(key, [])
                if match.group(1) not in found[key]:
                    found[key].append(match.group(1))
            else:
                found.setdefault(key, match.group(1))
    return found, buffered


def get(url, cookie=None, context=None):
    """Return (status, headers, body) for a GET, or (0, {}, '')."""
    request = urllib.request.Request(url)
    if cookie:
        request.add_header("Cookie", cookie)
    try:
        with urllib.request.urlopen(request, timeout=10, context=context) as reply:
            return reply.status, dict(reply.headers), reply.read().decode()
    except urllib.error.HTTPError as error:
        return error.code, dict(error.headers), error.read().decode()
    except Exception as error:  # connection refused, handshake failure
        return 0, {}, str(error)


def post(url, payload, context=None):
    request = urllib.request.Request(
        url, data=payload.encode(), headers={"Content-Type": "application/xml"}
    )
    try:
        with urllib.request.urlopen(request, timeout=10, context=context) as reply:
            return reply.status, dict(reply.headers), reply.read().decode()
    except urllib.error.HTTPError as error:
        return error.code, dict(error.headers), error.read().decode()
    except Exception as error:
        return 0, {}, str(error)


def main():
    # A browser that refuses the certificate is the documented reaction, so
    # the walk turns verification off and compares fingerprints itself.
    unverified = ssl._create_unverified_context()
    process = spawn()
    try:
        found, console = collect(process, time.time() + START_DEADLINE)
        if not found:
            print("FAIL: nothing was printed — the installer never got started")
            print("\n".join(console))
            return 1

        check("the console prints a web address", "url" in found,
              "no `Web UI:` line")
        check("the console prints a pairing code", "code" in found,
              "no `pairing code:` line")
        check("the console prints a certificate fingerprint",
              "fingerprint" in found, "no `certificate SHA-256:` line")

        # A listener that could not bind prints its address and then says so on
        # standard error.  Without this check the refusal shows up later as a
        # rejected pairing code, which sends the reader after the wrong bug.
        if any("LAN listener is off" in line or "Address already in use" in line
               for line in console):
            print("FAIL: the LAN listener could not bind — another process "
                  "holds the port (8443)")
            print("\n".join(console[-6:]))
            return 1

        urls = found.get("url", [])
        code = found.get("code", "")
        loopback = next((u for u in urls if u.startswith("http://")), None)
        if loopback:
            # The console prints a trailing slash; joining one here would make
            # the request //api/wizard, which is a different path.
            loopback = loopback.rstrip("/")
        lan_url = next((u for u in urls if u.startswith("https://")), None)
        lan_port = urlparse(lan_url).port if lan_url else None

        # Both listeners bind after they print: the fingerprint is written
        # before run-server opens its socket.  Poll for readiness instead of
        # treating the print as the signal.
        ready = time.time() + 20
        while time.time() < ready:
            loop_ok = bool(loopback) and \
                get(f"{loopback}/api/wizard")[0] == 200
            lan_ok = bool(lan_port) and \
                get(f"https://127.0.0.1:{lan_port}/api/wizard",
                    context=unverified)[0] == 401
            if loop_ok and lan_ok:
                break
            time.sleep(0.25)

        # The loopback listener asks nothing: no code, no cookie.
        status, headers, body = (get(f"{loopback}/api/wizard")
                                 if loopback else (0, {}, ""))
        check("the loopback listener serves without a cookie", status == 200,
              f"status {status} headers={headers} body={body[:200]}")
        check("and it answers with the wizard's shape",
              "<wizard" in body and 'step="' in body, body[:160])

        # The LAN listener asks first.
        if lan_port:
            base = f"https://127.0.0.1:{lan_port}"
            status, _, body = get(f"{base}/api/wizard", context=unverified)
            check("the LAN listener refuses an unpaired request",
                  status == 401, f"status {status} {body[:80]}")

            status, headers, body = post(
                f"{base}/api/pair", f"<pair><code>{code}</code></pair>",
                unverified)
            cookie = headers.get("Set-Cookie", "")
            check("the right pairing code is accepted", status == 200,
                  f"status {status} {body[:80]}")
            check("and it answers with a cookie",
                  "gradus-session=" in cookie, cookie)

            if "gradus-session=" in cookie:
                token = cookie.split("gradus-session=")[1].split(";")[0]
                status, _, body = get(f"{base}/api/wizard",
                                      cookie=f"gradus-session={token}",
                                      context=unverified)
                check("a request carrying the cookie is admitted",
                      status == 200, f"status {status}")
        else:
            check("the LAN listener printed a TLS address", False,
                  f"got {urls!r}, expected an https:// URL")

        # "Outside a checkout and without the variable, the interactive mode
        # falls back to the console": run somewhere with no gradus/web and
        # no GRADUS_WEB_ROOT, and nothing must be served.
        nowhere = subprocess.Popen(
            ["guix", "shell", "-q", "guix", "guile", "gnutls", "--",
             "guile", "-L", REPO, "-s", os.path.join(REPO, "gradus/script.scm")],
            cwd="/",
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            start_new_session=True,
            env={k: v for k, v in os.environ.items() if k != "GRADUS_WEB_ROOT"},
        )
        try:
            fallback, _ = collect(nowhere, time.time() + 30)
        finally:
            stop(nowhere)
        check("without assets the installer does not start a server",
              "url" not in fallback,
              f"printed {fallback.get('url')!r} from a directory with no web root")
    finally:
        stop(process)

    if failures:
        # The console is the contract: when a check fails, show what the
        # installer actually said rather than only what was missing.
        print("--- console ---")
        for line in console:
            print(line)

    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
