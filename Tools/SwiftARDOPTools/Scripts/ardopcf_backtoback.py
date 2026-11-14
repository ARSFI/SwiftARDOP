#!/usr/bin/env python3
"""Back-to-back interoperability test: ardopcf <-> SwiftARDOP, no audio hardware.

ardopcf -> SwiftARDOP: ardopcf runs with the NOSOUND dummy device and `-T`
(write TX WAV); the TXFRAME host command sends each classic 4FSK data frame
with random full-length data and each control frame with known parameters.
`ardop-b2b stream` decodes each WAV; data payloads are compared with
ardopcf's TXFRAME debug log line, control frames with what was requested.

SwiftARDOP -> ardopcf: ardop-b2b writes each frame (seeded payload, 240 ms
leader) to WAV; `ardopcf --decodewav` in PROTOCOLMODE RXO decodes it and the
eutf8 payload (or the control-frame report) in its log is compared.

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
    ("4PSK.200.100S.E", 0x42, 16), ("4PSK.200.100S.O", 0x43, 16),
    ("4PSK.200.100.E", 0x40, 64), ("4PSK.200.100.O", 0x41, 64),
    ("8PSK.200.100.E", 0x44, 108), ("8PSK.200.100.O", 0x45, 108),
    ("16QAM.200.100.E", 0x46, 128), ("16QAM.200.100.O", 0x47, 128),
    ("4PSK.500.100.E", 0x50, 128), ("4PSK.500.100.O", 0x51, 128),
    ("8PSK.500.100.E", 0x52, 216), ("8PSK.500.100.O", 0x53, 216),
    ("16QAM.500.100.E", 0x54, 256), ("16QAM.500.100.O", 0x55, 256),
    ("4PSK.1000.100.E", 0x60, 256), ("4PSK.1000.100.O", 0x61, 256),
    ("8PSK.1000.100.E", 0x62, 432), ("8PSK.1000.100.O", 0x63, 432),
    ("16QAM.1000.100.E", 0x64, 512), ("16QAM.1000.100.O", 0x65, 512),
    ("4PSK.2000.100.E", 0x70, 512), ("4PSK.2000.100.O", 0x71, 512),
    ("8PSK.2000.100.E", 0x72, 864), ("8PSK.2000.100.O", 0x73, 864),
    ("16QAM.2000.100.E", 0x74, 1024), ("16QAM.2000.100.O", 0x75, 1024),
]


ARQ_SESSION = 0x5A

# Control frames: (label, ardopcf TXFRAME arguments, ardop-b2b control arguments,
#                  session for the SwiftARDOP receiver, regex on ardop-b2b stream
#                  output, regex on ardopcf's RXO decode log)
CONTROL_FRAMES = [
    ("ConReq500M", "ConReq500M W1XYZ K1ABC", ["conreq", "K1ABC", "W1XYZ", "500M"], None,
     r"CONREQ 500M K1ABC>W1XYZ", rb"ConReq500M frame received OK"),
    ("ConReq2000F", "ConReq2000F W1XYZ-7 K1ABC", ["conreq", "K1ABC", "W1XYZ-7", "2000F"], None,
     r"CONREQ 2000F K1ABC>W1XYZ-7", rb"ConReq2000F frame received OK"),
    ("Ping", "Ping W1XYZ K1ABC", ["ping", "K1ABC", "W1XYZ"], None,
     r"PING K1ABC>W1XYZ", rb"PING K1ABC>W1XYZ"),
    ("IDFrame", "IDFrame K1ABC FM19ab", ["id", "K1ABC", "FM19ab"], None,
     r"ID K1ABC \[FM19AB\]", rb"IDFrame: K1ABC \[FM19ab\]"),
    ("ConAck500", f"ConAck500 240 0x{ARQ_SESSION:02X}", ["conack", "3A", "240", f"{ARQ_SESSION:02X}"], ARQ_SESSION,
     r"CONACK type=0x3A leader=240ms", rb"Remote leader timing reported: 240 ms"),
    ("PingAck", "PingAck 12 80", ["pingack", "12", "80"], None,
     r"PINGACK S:N=12 quality=80", rb"PingAck data is S:N=12 and Quality=80"),
    ("DataACK", f"DataACK 90 0x{ARQ_SESSION:02X}", ["ack", "90", f"{ARQ_SESSION:02X}"], ARQ_SESSION,
     r"decoded type=0xFA quality=90", rb"DataAck FrameType \(0xFA\)"),
    ("DataNAK", f"DataNAK 50 0x{ARQ_SESSION:02X}", ["nak", "50", f"{ARQ_SESSION:02X}"], ARQ_SESSION,
     r"decoded type=0x06 quality=50", rb"DataNAK frame received OK"),
    ("BREAK", f"BREAK 0x{ARQ_SESSION:02X}", ["short", "23", f"{ARQ_SESSION:02X}"], ARQ_SESSION,
     r"decoded type=0x23", rb"BREAK frame received OK"),
    ("IDLE", f"IDLE 0x{ARQ_SESSION:02X}", ["short", "24", f"{ARQ_SESSION:02X}"], ARQ_SESSION,
     r"decoded type=0x24", rb"IDLE frame received OK"),
    ("DISC", f"DISC 0x{ARQ_SESSION:02X}", ["short", "29", f"{ARQ_SESSION:02X}"], ARQ_SESSION,
     r"decoded type=0x29", rb"DISC frame received OK"),
    ("END", f"END 0x{ARQ_SESSION:02X}", ["short", "2C", f"{ARQ_SESSION:02X}"], ARQ_SESSION,
     r"decoded type=0x2C", rb"END frame received OK"),
    ("ConRejBusy", f"ConRejBusy 0x{ARQ_SESSION:02X}", ["short", "2D", f"{ARQ_SESSION:02X}"], ARQ_SESSION,
     r"decoded type=0x2D", rb"ConRejBusy frame received OK"),
    ("ConRejBW", f"ConRejBW 0x{ARQ_SESSION:02X}", ["short", "2E", f"{ARQ_SESSION:02X}"], ARQ_SESSION,
     r"decoded type=0x2E", rb"ConRejBW frame received OK"),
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
        for _, txframe, _, _, _, _ in CONTROL_FRAMES:
            commands += [f"TXFRAME {txframe}", ("SLEEP", 2.2)]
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
        decoded = match.group(1) if match else ""
        # ardopcf truncates long debug lines, so the log may hold only a prefix of the payload.
        truncated = len(expected) < 2 * int(count)
        ok = bool(match) and len(decoded) == 2 * int(count) and (decoded.startswith(expected) if truncated else decoded == expected)
        detail = f"first {len(expected) // 2} bytes checked (ardopcf log truncated)" if ok and truncated else ("" if ok else output.strip().splitlines()[-1][:120])
        results.append((name, int(count), ok, detail))
    if len(sent) != len(FRAMES):
        results.append(("(missing)", 0, False, f"{len(sent)} data frames logged"))
    control_wavs = wavs[len(sent):]
    for (label, _, _, session, pattern, _), wav in zip(CONTROL_FRAMES, control_wavs):
        output = b2b(tool, "stream", wav, *([f"{session:02X}"] if session is not None else []))
        ok = re.search(pattern, output) is not None
        results.append((label, 0, ok, "" if ok else output.strip().splitlines()[-1]))
    if len(control_wavs) != len(CONTROL_FRAMES):
        results.append(("(missing)", 0, False, f"{len(control_wavs)} control WAVs for {len(CONTROL_FRAMES)} frames"))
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

    for label, _, control_args, _, _, pattern in CONTROL_FRAMES:
        wav = os.path.join(workdir, f"swift_{label}.wav")
        b2b(tool, "control", *control_args, "12", wav)
        logdir = os.path.join(workdir, f"log_{label}")
        os.makedirs(logdir, exist_ok=True)
        subprocess.run([ardopcf, "-G", "0", "-l", logdir, "-H", "PROTOCOLMODE RXO", "-d", wav, str(DECODE_PORT)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
        log = open(glob.glob(os.path.join(logdir, "ARDOPDebug*.log"))[0], "rb").read()
        ok = re.search(pattern, log) is not None
        results.append((label, 0, ok, "" if ok else "not reported by ardopcf"))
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
            size = f"{length:4} bytes" if length else "  control "
            print(f"  {name:18} {size}  {'MATCH' if ok else 'FAIL '}  {detail}")
    print(f"\nWAVs and logs: {workdir}")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
