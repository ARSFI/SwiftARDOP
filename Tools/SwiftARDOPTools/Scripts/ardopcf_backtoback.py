#!/usr/bin/env python3
"""Back-to-back interoperability test: ardopcf <-> SwiftARDOP, no audio hardware.

ardopcf -> SwiftARDOP: ardopcf runs with the NOSOUND dummy device and `-T`
(write TX WAV); the TXFRAME host command sends each classic 4FSK frame with
random full-length data.  ardop-b2b decodes each WAV and the payload is
compared with ardopcf's TXFRAME debug log line.

SwiftARDOP -> ardopcf: ardop-b2b writes each frame (seeded payload, 240 ms
leader) to WAV; `ardopcf --decodewav` in PROTOCOLMODE RXO decodes it and the
eutf8 payload in its log is compared.

Usage (from Tools/SwiftARDOPTools):
    swift build -c release
    Scripts/ardopcf_backtoback.py [--ardopcf PATH] [--workdir DIR]
"""

import argparse
import glob
import os
import random
import re
import socket
import subprocess
import sys
import tempfile
import time

DEFAULT_ARDOPCF = os.path.expanduser("~/Developer/XCode/MacWinlink/Vendor/ardopcf/ardopcf")
HOST_PORT = 18515      # away from ardopcf's default 8515 so a running MacWinlink is unaffected
DECODE_PORT = 18516
FEC_SESSION = 0x3F

# (ardopcf frame name, frame type, max payload bytes)
FRAMES = [
    ("4FSK.200.50S.E", 0x48, 16), ("4FSK.200.50S.O", 0x49, 16),
    ("4FSK.500.100S.E", 0x4C, 32), ("4FSK.500.100S.O", 0x4D, 32),
    ("4FSK.500.100.E", 0x4A, 64), ("4FSK.500.100.O", 0x4B, 64),
    ("4FSK.2000.600S.E", 0x7C, 200), ("4FSK.2000.600S.O", 0x7D, 200),
    ("4FSK.2000.600.E", 0x7A, 600), ("4FSK.2000.600.O", 0x7B, 600),
]


def host_session(port, commands):
    """Sends host commands (CR-terminated) to ardopcf; ("SLEEP", s) pauses while draining replies."""
    sock = socket.create_connection(("127.0.0.1", port))
    sock.settimeout(0.2)

    def drain(seconds):
        end = time.time() + seconds
        while time.time() < end:
            try:
                sock.recv(4096)
            except socket.timeout:
                pass

    for command in commands:
        if isinstance(command, tuple):
            drain(command[1])
        else:
            sock.sendall((command + "\r").encode())
            drain(0.5)
    sock.close()


def from_eutf8(raw):
    """Minimal eutf8 decoder: \\XX escapes and zero-width-space separators."""
    out, i = bytearray(), 0
    while i < len(raw):
        if raw[i:i + 3] == b"\xe2\x80\x8b":
            i += 3
        elif raw[i] == 0x5C and re.fullmatch(rb"[0-9A-F]{2}", raw[i + 1:i + 3]):
            out.append(int(raw[i + 1:i + 3], 16))
            i += 3
        else:
            out.append(raw[i])
            i += 1
    return bytes(out)


def b2b(tool, *args):
    return subprocess.run([tool, *args], capture_output=True, text=True).stdout


def ardopcf_to_swift(ardopcf, tool, workdir):
    os.makedirs(workdir, exist_ok=True)
    process = subprocess.Popen(
        [ardopcf, "-G", "0", "-l", workdir, "-T", "-i", "NOSOUND", "-o", "NOSOUND", str(HOST_PORT)],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(1.5)
        commands = ["INITIALIZE", "MYCALL N0CALL"]
        for name, _, _ in FRAMES:
            # WAV names have one-second resolution; space frames apart.
            commands += [f"TXFRAME {name} _ 0x{FEC_SESSION:02X}", ("SLEEP", 2.2)]
        host_session(HOST_PORT, commands)
    finally:
        process.terminate()
        process.wait()

    log = open(glob.glob(os.path.join(workdir, "ARDOPDebug*.log"))[0]).read()
    sent = re.findall(r"TXFRAME (\S+) with (\d+) bytes of data using sessionid=[0-9A-F]+: *(.*)", log)
    wavs = sorted(glob.glob(os.path.join(workdir, "ARDOP_txfaudio_*.wav")))
    results = []
    for (name, count, payload), wav in zip(sent, wavs):
        expected = payload.replace(" ", "")
        output = b2b(tool, "stream", wav)  # streaming receiver, unconnected (FEC) context
        match = re.search(r"payload=([0-9A-F]*)", output)
        ok = bool(match) and match.group(1) == expected
        results.append((name, int(count), ok, "" if ok else output.strip().splitlines()[-1]))
    if len(results) != len(FRAMES):
        results.append(("(missing)", 0, False, f"{len(sent)} frames logged, {len(wavs)} WAVs"))
    return results


def swift_to_ardopcf(ardopcf, tool, workdir):
    os.makedirs(workdir, exist_ok=True)
    results = []
    for name, frame_type, length in FRAMES:
        rng = random.Random(frame_type)
        expected = bytes(rng.randrange(256) for _ in range(length))
        wav = os.path.join(workdir, f"swift_{frame_type:02X}.wav")
        b2b(tool, "encode", f"{frame_type:02X}", expected.hex().upper(), f"{FEC_SESSION:02X}", "12", wav)

        logdir = os.path.join(workdir, f"log_{frame_type:02X}")
        os.makedirs(logdir, exist_ok=True)
        subprocess.run([ardopcf, "-G", "0", "-l", logdir, "-H", "PROTOCOLMODE RXO", "-d", wav, str(DECODE_PORT)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
        log = open(glob.glob(os.path.join(logdir, "ARDOPDebug*.log"))[0], "rb").read()
        status = re.search(rb"Decode (PASS|FAIL),\s+Quality= *(\d+),\s+RS fixed (\d+)", log)
        data = re.search(rb"bytes of data \(eutf8\):\n(.*?)\n\d\d:\d\d:\d\d\.\d{3} ", log, re.S)
        ok = bool(status) and status.group(1) == b"PASS" and bool(data) and from_eutf8(data.group(1)) == expected
        detail = f"quality {status.group(2).decode()}, RS fixed {status.group(3).decode()}" if status else "no decode"
        results.append((name, length, ok, detail))
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ardopcf", default=DEFAULT_ARDOPCF)
    parser.add_argument("--tool", default=os.path.join(os.path.dirname(__file__), "..", ".build", "release", "ardop-b2b"))
    parser.add_argument("--workdir", default=None, help="keep WAVs and logs here (default: temporary directory)")
    args = parser.parse_args()
    workdir = args.workdir or tempfile.mkdtemp(prefix="ardop-b2b-")

    failures = 0
    for title, run, sub in (("ardopcf -> SwiftARDOP", ardopcf_to_swift, "ardopcf_tx"),
                            ("SwiftARDOP -> ardopcf", swift_to_ardopcf, "swift_tx")):
        print(f"\n{title}")
        for name, length, ok, detail in run(args.ardopcf, args.tool, os.path.join(workdir, sub)):
            failures += not ok
            print(f"  {name:18} {length:4} bytes  {'MATCH' if ok else 'FAIL '}  {detail}")
    print(f"\nWAVs and logs: {workdir}")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
