#!/usr/bin/env python3
"""Type a string into a guest through the QEMU monitor.

GRUB reads the passphrase from the console, and the console here is a serial
line the host cannot write with `echo`: the keyboard is the monitor's.  One
`sendkey` per character, with a pause between them -- consecutive identical
keys in a single call are coalesced by the guest, which silently corrupts the
input (the same trap the manual walkthrough hit).

    send-keys.py SOCKET STRING
"""
import socket
import sys
import time

KEY_NAMES = {
    "-": "minus", "_": "shift-minus", ".": "dot", "/": "slash", " ": "spc",
}


def key_for(ch):
    if ch.isalpha() or ch.isdigit():
        return ch.lower()
    if ch in KEY_NAMES:
        return KEY_NAMES[ch]
    raise SystemExit(f"no keycode for {ch!r}")


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    path, text = sys.argv[1], sys.argv[2]
    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.connect(path)
    time.sleep(0.5)
    sock.recv(4096)                      # the monitor's banner
    for ch in text:
        sock.sendall(f"sendkey {key_for(ch)}\n".encode())
        time.sleep(0.25)
        try:
            sock.recv(4096)
        except OSError:
            pass
    sock.sendall(b"sendkey ret\n")
    time.sleep(0.3)
    sock.close()


if __name__ == "__main__":
    main()
