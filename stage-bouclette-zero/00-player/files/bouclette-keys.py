#!/usr/bin/env python3
"""
bouclette-keys.py — Keyboard handler for the bouclette kiosk.
Reads raw key events from /dev/input and sends commands to mpv via IPC socket.
"""

import evdev
import selectors
import socket
import json
import os
import time

MPV_SOCKET = '/tmp/mpv.sock'

# key code → mpv IPC command (list)
# Both commands wrap around at the ends of the playlist because mpv runs with
# --loop-playlist=inf.
MPV_COMMANDS = {
    evdev.ecodes.KEY_PAGEUP:   ["playlist-prev"],
    evdev.ecodes.KEY_PAGEDOWN: ["playlist-next"],
}

INTERESTING_KEYS = set(MPV_COMMANDS)


def find_keyboards():
    keyboards = []
    for path in evdev.list_devices():
        try:
            dev = evdev.InputDevice(path)
            caps = dev.capabilities()
            if evdev.ecodes.EV_KEY not in caps:
                continue
            if set(caps[evdev.ecodes.EV_KEY]) & INTERESTING_KEYS:
                keyboards.append(dev)
        except Exception:
            pass
    return keyboards


def connect_mpv():
    while True:
        if os.path.exists(MPV_SOCKET):
            try:
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.connect(MPV_SOCKET)
                print("[keys] Connected to mpv IPC socket", flush=True)
                return s
            except Exception:
                pass
        time.sleep(1)


def mpv_send(sock, command):
    """Send a command to mpv. Drain pending responses first to prevent
    the kernel socket buffer from filling up (mpv replies to every command)."""
    sock.setblocking(False)
    try:
        while True:
            data = sock.recv(4096)
            if not data:
                raise ConnectionError("mpv socket closed")
    except BlockingIOError:
        pass  # buffer drained
    finally:
        sock.setblocking(True)
    msg = json.dumps({"command": command}) + "\n"
    sock.sendall(msg.encode())


def main():
    print("[keys] Waiting for mpv IPC socket...", flush=True)
    mpv_sock = connect_mpv()

    sel = selectors.DefaultSelector()
    keyboards = []
    known_paths = set()

    def scan_devices():
        """Register any new input devices that appeared since last scan."""
        for dev in find_keyboards():
            if dev.path not in known_paths:
                print(f"[keys] Found device: {dev.name} ({dev.path})", flush=True)
                sel.register(dev, selectors.EVENT_READ)
                keyboards.append(dev)
                known_paths.add(dev.path)

    scan_devices()
    print(f"[keys] Listening on {len(keyboards)} device(s)", flush=True)

    while True:
        ready = sel.select(timeout=2)

        if not ready:
            # Idle tick: look for newly plugged keyboards
            scan_devices()
            continue

        for key, _ in ready:
            dev = key.fileobj
            try:
                for event in dev.read():
                    if event.type != evdev.ecodes.EV_KEY:
                        continue
                    if event.value != 1:  # 1 = key down only
                        continue
                    code = event.code

                    if code in MPV_COMMANDS:
                        try:
                            mpv_send(mpv_sock, MPV_COMMANDS[code])
                        except Exception:
                            print("[keys] mpv socket lost — reconnecting", flush=True)
                            try:
                                mpv_sock.close()
                            except Exception:
                                pass
                            mpv_sock = connect_mpv()
                            try:
                                mpv_send(mpv_sock, MPV_COMMANDS[code])
                            except Exception:
                                pass

            except OSError:
                # Keyboard device was unplugged
                sel.unregister(dev)
                keyboards.remove(dev)
                known_paths.discard(dev.path)
                print(f"[keys] Device removed: {dev.path}", flush=True)


if __name__ == "__main__":
    main()
