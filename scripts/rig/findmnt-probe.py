#!/usr/bin/env python3
"""Boot an installed disk and ask it what it actually mounted.

The rig's assertions come from the serial transcript of the install; this is
the other half -- the running system's own view of the mounts, which is what
the declaration promised.  The console is driven through a local pty: that is
the only channel in which characters have arrived unaltered (see
docs/testing.md).

Usage: findmnt-probe.py <disk.qcow2> [disk2.qcow2]
"""
import os
import re
import select
import signal
import subprocess
import sys
import time

DISK = sys.argv[1]
REST = sys.argv[2:]
# A disk installed as UEFI will not boot under SeaBIOS, and the failure is
# silent: no serial output at all.  --uefi loads the firmware the same way
# the rig does, as pflash.
UEFI = "--uefi" in REST
DISK2 = next((a for a in REST if not a.startswith("--")), None)
PASSWORD = "pw123456"

# A fifo pair rather than a pty: qemu's "char device redirected" line is
# block-buffered on a pipe and only appears when qemu exits, so reading
# stdout for the pty name deadlocks.  pipe: gives two named fifos -- one in,
# one out -- with no stdout parsing and no buffering question.
SERIAL = "/tmp/findmnt-serial"
# qemu does not create them: both fifos have to exist before it starts.
for side in (".in", ".out"):
    try:
        os.unlink(SERIAL + side)
    except FileNotFoundError:
        pass
    os.mkfifo(SERIAL + side)

cmd = [
    "qemu-system-x86_64", "-enable-kvm", "-m", "2048", "-display", "none",
    "-serial", "pipe:" + SERIAL,
    "-drive", "file=%s,if=virtio,format=qcow2" % DISK,
]
if DISK2:
    cmd += ["-drive", "file=%s,if=virtio,format=qcow2" % DISK2]
if UEFI:
    # The firmware only boots what its NVRAM says, and Guix installs no
    # fallback \\EFI\\BOOT\\BOOTX64.EFI: a fresh vars image therefore reports
    # "No bootable option or device was found" on a perfectly good disk.  The
    # cell's own vars carries the Boot entry the install wrote.
    code = os.environ.get("OVMF_CODE", "/usr/share/qemu/ovmf-x86_64-code.bin")
    cell_vars = os.path.join(os.path.dirname(os.path.abspath(DISK)), "ovmf-vars.bin")
    template = os.environ.get(
        "OVMF_VARS",
        cell_vars if os.path.exists(cell_vars)
        else "/usr/share/qemu/ovmf-x86_64-vars.bin")
    vars_copy = "/tmp/findmnt-ovmf-vars.bin"
    import shutil
    shutil.copyfile(template, vars_copy)
    cmd += [
        "-drive", "if=pflash,format=raw,readonly=on,file=" + code,
        "-drive", "if=pflash,format=raw,file=" + vars_copy,
    ]

proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                        text=True, start_new_session=True)
assert proc.stdout is not None  # stdout=PIPE

assert proc.stdout is not None  # stdout=PIPE, drained only at exit

# qemu creates both fifos; opening them blocks until the other end exists,
# which is exactly the handshake we want.
deadline = time.time() + 30
while time.time() < deadline and not os.path.exists(SERIAL + ".in"):
    time.sleep(0.2)
if not os.path.exists(SERIAL + ".in"):
    print("FAIL: qemu did not create the serial fifos")
    proc.send_signal(signal.SIGKILL)
    sys.exit(1)

# A fifo open blocks until the other end exists, and qemu opens its ends
# when the guest first uses the serial, not at start-up -- so both ends are
# opened non-blocking and retried until the peer is there.
def open_fifo(path, flags, budget=120):
    end = time.time() + budget
    while time.time() < end:
        try:
            return os.open(path, flags | os.O_NONBLOCK)
        except OSError:
            if proc.poll() is not None:
                raise SystemExit("FAIL: qemu exited before the fifo opened")
            time.sleep(0.5)
    raise SystemExit("FAIL: no peer on %s" % path)


con_out = open_fifo(SERIAL + ".out", os.O_RDONLY | os.O_NOCTTY)
con_in = open_fifo(SERIAL + ".in", os.O_WRONLY | os.O_NOCTTY)
print("serial fifos: %s.in/.out" % SERIAL, flush=True)


def read_until(needles, timeout=180):
    """Everything seen until one of NEEDLES appears, or what was seen on timeout."""
    seen = []
    end = time.time() + timeout
    while time.time() < end:
        try:
            ready, _, _ = select.select([con_out], [], [], 1.0)
            if ready:
                chunk = os.read(con_out, 4096).decode("utf-8", "replace")
                seen.append(chunk)
                joined = "".join(seen)
                for needle in needles:
                    if needle in joined:
                        return joined
        except OSError:
            break
    return "".join(seen)


def send(text):
    for char in text:
        os.write(con_in, char.encode())
        time.sleep(0.03)


# 1. wait for the login prompt
boot = read_until(["login:"], timeout=180)
print("== login prompt ==", flush=True)
print(boot[-300:].replace("\r", ""))

# 2. log in
send("root\n")
read_until(["Password:"], timeout=30)
send(PASSWORD + "\n")
shell = read_until(["# ", "$ "], timeout=60)
print("== shell ==", flush=True)
print(shell[-300:].replace("\r", ""))

# 3. ask the running system what it mounted
send("findmnt -no SOURCE,FSTYPE,OPTIONS / ; "
     "findmnt -no SOURCE,FSTYPE,OPTIONS /gnu ; "
     "echo FINDMNT-DONE\n")
answer = read_until(["FINDMNT-DONE"], timeout=60)
print("== findmnt ==", flush=True)
print(answer.replace("\r", ""))

send("poweroff -f\n")
time.sleep(3)
try:
    proc.send_signal(signal.SIGKILL)
except ProcessLookupError:
    pass
for fd in (con_in, con_out):
    try:
        os.close(fd)
    except OSError:
        pass
for side in (".in", ".out"):
    try:
        os.unlink(SERIAL + side)
    except FileNotFoundError:
        pass
print("== done ==")
