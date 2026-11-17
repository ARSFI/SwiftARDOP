#!/usr/bin/env python3
"""Weak-signal comparison: SwiftARDOP and ardopcf receivers on identical noisy frames.

Each classic frame is transmitted by each modem (SwiftARDOP `encode`/`control`,
ardopcf TXFRAME `-T` captures, as in ardopcf_backtoback.py).  Every clean WAV
goes through `ardop-b2b channel` (ARDOP_Win's Channel.vb pink noise, plus an
optional frequency offset, sound-card clock error and Watterson fading) at a
range of S:N values and seeds, and the same noisy WAV is decoded by both
receivers (`ardop-b2b stream`, `ardopcf --decodewav`).

The threshold reported is upstream's criterion from FrameInfo.GetShiftUpThresholds:
the lowest S:N at which at least 4 of 5 tries decode, with every higher S:N
in the sweep also meeting it.

Usage (from Tools/SwiftARDOPTools):
    swift build -c release
    Scripts/ardopcf_channel.py [--trials 5] [--offset 0] [--ppm 0] [--fading moderate]
                               [--only 4FSK.200.50S.E,DataACK] [--source swift|ardopcf|both]
"""

import argparse
import concurrent.futures
import glob
import itertools
import os
import queue
import random
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(__file__))
from ardopcf_backtoback import (CONTROL_FRAMES, DEFAULT_ARDOPCF, FEC_SESSION, FRAMES, HOST_PORT,  # noqa: E402
                                from_eutf8, host_session)

import time  # noqa: E402

SN_RANGE = range(-14, 31, 2)
PORTS = queue.Queue()
for _port in range(18600, 18632):
    PORTS.put(_port)


def b2b(tool, *args):
    return subprocess.run([tool, *args], capture_output=True, text=True).stdout


# MARK: clean transmissions

class Case:
    """One clean transmission and how to recognise a correct decode of it."""

    def __init__(self, name, wav, payload=None, prefix=False, length=0,
                 session=None, swift_pattern=None, ardopcf_pattern=None):
        self.name, self.wav, self.payload, self.prefix, self.length = name, wav, payload, prefix, length
        self.session, self.swift_pattern, self.ardopcf_pattern = session, swift_pattern, ardopcf_pattern


def swift_cases(tool, workdir, wanted):
    os.makedirs(workdir, exist_ok=True)
    cases = []
    for name, frame_type, length in FRAMES:
        if wanted and name not in wanted:
            continue
        rng = random.Random(frame_type)
        payload = bytes(rng.randrange(256) for _ in range(length))
        wav = os.path.join(workdir, f"swift_{frame_type:02X}.wav")
        b2b(tool, "encode", f"{frame_type:02X}", payload.hex().upper(), f"{FEC_SESSION:02X}", "12", wav)
        cases.append(Case(name, wav, payload=payload, length=length))
    for label, _, control_args, session, swift_pattern, ardopcf_pattern in CONTROL_FRAMES:
        if wanted and label not in wanted:
            continue
        wav = os.path.join(workdir, f"swift_{label}.wav")
        b2b(tool, "control", *control_args, "12", wav)
        cases.append(Case(label, wav, session=session, swift_pattern=swift_pattern, ardopcf_pattern=ardopcf_pattern))
    return cases


def ardopcf_cases(ardopcf, workdir, wanted):
    os.makedirs(workdir, exist_ok=True)
    data = [f for f in FRAMES if not wanted or f[0] in wanted]
    control = [c for c in CONTROL_FRAMES if not wanted or c[0] in wanted]
    process = subprocess.Popen(
        [ardopcf, "-G", "0", "-l", workdir, "-T", "-i", "NOSOUND", "-o", "NOSOUND", str(HOST_PORT)],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        time.sleep(1.5)
        commands = ["INITIALIZE", "MYCALL N0CALL"]
        for name, _, _ in data:
            commands += [f"TXFRAME {name} _ 0x{FEC_SESSION:02X}", ("SLEEP", 2.2)]
        for _, txframe, _, _, _, _ in control:
            commands += [f"TXFRAME {txframe}", ("SLEEP", 2.2)]
        host_session(HOST_PORT, commands)
    finally:
        process.terminate()
        process.wait()
    log = open(glob.glob(os.path.join(workdir, "ARDOPDebug*.log"))[0]).read()
    sent = re.findall(r"TXFRAME (\S+) with (\d+) bytes of data using sessionid=[0-9A-F]+: *(.*)", log)
    wavs = sorted(glob.glob(os.path.join(workdir, "ARDOP_txfaudio_*.wav")))
    if len(sent) != len(data) or len(wavs) != len(data) + len(control):
        sys.exit(f"ardopcf produced {len(sent)} data frames and {len(wavs)} WAVs for {len(data)} + {len(control)}")
    cases = []
    for (name, count, logged), wav in zip(sent, wavs):
        digits = logged.replace(" ", "")
        payload = bytes.fromhex(digits[: len(digits) // 2 * 2])  # the truncation may split a byte
        # ardopcf truncates long debug lines; check the logged prefix and the length.
        cases.append(Case(name, wav, payload=payload, prefix=len(payload) < int(count), length=int(count)))
    for (label, _, _, session, swift_pattern, ardopcf_pattern), wav in zip(control, wavs[len(data):]):
        cases.append(Case(label, wav, session=session, swift_pattern=swift_pattern, ardopcf_pattern=ardopcf_pattern))
    return cases


# MARK: decoding

def swift_decodes(tool, case, wav):
    output = b2b(tool, "stream", wav, *([f"{case.session:02X}"] if case.session is not None else []))
    if case.swift_pattern:
        return re.search(case.swift_pattern, output) is not None
    match = re.search(r"payload=([0-9A-F]*)", output)
    if not match or len(match.group(1)) != 2 * case.length:
        return False
    decoded = bytes.fromhex(match.group(1))
    return decoded.startswith(case.payload) if case.prefix else decoded == case.payload


def ardopcf_decodes(ardopcf, case, wav, logdir):
    port = PORTS.get()
    try:
        os.makedirs(logdir, exist_ok=True)
        for old in glob.glob(os.path.join(logdir, "*")):
            os.remove(old)
        subprocess.run([ardopcf, "-G", "0", "-l", logdir, "-H", "PROTOCOLMODE RXO", "-d", wav, str(port)],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
    finally:
        PORTS.put(port)
    logs = glob.glob(os.path.join(logdir, "ARDOPDebug*.log"))
    if not logs:
        return False
    log = open(logs[0], "rb").read()
    if case.ardopcf_pattern:
        return re.search(case.ardopcf_pattern, log) is not None
    data = re.search(rb"bytes of data \(eutf8\):\n(.*?)\n\d\d:\d\d:\d\d\.\d{3} ", log, re.S)
    if not re.search(rb"Decode PASS", log) or not data:
        return False
    decoded = from_eutf8(data.group(1))
    return len(decoded) == case.length and (decoded.startswith(case.payload) if case.prefix else decoded == case.payload)


def trial(args, case, sn, seed, workdir):
    tag = f"{os.path.basename(case.wav)[:-4]}_{sn}_{seed}"
    noisy = os.path.join(workdir, tag + ".wav")
    b2b(args.tool, "channel", case.wav, noisy, str(sn), str(seed), str(args.offset), str(args.ppm),
        *([args.fading] if args.fading else []))
    swift = swift_decodes(args.tool, case, noisy)
    ardopcf = ardopcf_decodes(args.ardopcf, case, noisy, os.path.join(workdir, "log_" + tag))
    os.remove(noisy)
    return swift, ardopcf


def threshold(counts, trials):
    """Lowest S:N from which every point decodes at least 4/5 of tries (None if never)."""
    best = None
    for sn in reversed(SN_RANGE):
        if counts[sn] * 5 >= 4 * trials:
            best = sn
        else:
            break
    return best


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ardopcf", default=DEFAULT_ARDOPCF)
    parser.add_argument("--tool", default=os.path.join(os.path.dirname(__file__), "..", ".build", "release", "ardop-b2b"))
    parser.add_argument("--workdir", default=None)
    parser.add_argument("--trials", type=int, default=5)
    parser.add_argument("--offset", type=float, default=0, help="frequency offset, Hz")
    parser.add_argument("--ppm", type=float, default=0, help="transmit sound-card clock error, ppm")
    parser.add_argument("--fading", choices=["good", "moderate", "poor", "flutter"])
    parser.add_argument("--only", default="", help="comma-separated frame names")
    parser.add_argument("--source", choices=["swift", "ardopcf", "both"], default="both")
    parser.add_argument("--jobs", type=int, default=os.cpu_count() or 4)
    args = parser.parse_args()
    workdir = args.workdir or tempfile.mkdtemp(prefix="ardop-channel-")
    wanted = set(filter(None, args.only.split(",")))

    sources = []
    if args.source in ("swift", "both"):
        sources.append(("SwiftARDOP TX", swift_cases(args.tool, os.path.join(workdir, "swift_tx"), wanted)))
    if args.source in ("ardopcf", "both"):
        sources.append(("ardopcf TX", ardopcf_cases(args.ardopcf, os.path.join(workdir, "ardopcf_tx"), wanted)))

    conditions = f"offset {args.offset:+g} Hz, clock {args.ppm:+g} ppm, fading {args.fading or 'none'}"
    print(f"Pink noise (Channel.vb) 0-3 kHz; {conditions}; {args.trials} tries per point")
    print("Threshold = lowest S:N with >= 4/5 decodes at it and every higher point.\n")
    worse = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        for title, cases in sources:
            print(title)
            print(f"  {'frame':18} {'SwiftARDOP':>10} {'ardopcf':>8}  delta")
            for case in cases:
                trialdir = os.path.join(workdir, "trials")
                os.makedirs(trialdir, exist_ok=True)
                jobs = {(sn, seed): pool.submit(trial, args, case, sn, seed, trialdir)
                        for sn, seed in itertools.product(SN_RANGE, range(1, args.trials + 1))}
                swift_counts = {sn: 0 for sn in SN_RANGE}
                ardopcf_counts = {sn: 0 for sn in SN_RANGE}
                for (sn, _), job in jobs.items():
                    swift, ardopcf = job.result()
                    swift_counts[sn] += swift
                    ardopcf_counts[sn] += ardopcf
                s, a = threshold(swift_counts, args.trials), threshold(ardopcf_counts, args.trials)
                fmt = lambda t: "never" if t is None else f"{t:+d} dB"
                if s is None or a is None:
                    delta = ""
                else:
                    delta = f"{s - a:+d} dB" + ("  (SwiftARDOP worse)" if s > a else "")
                worse += s is None and a is not None or (s is not None and a is not None and s > a)
                print(f"  {case.name:18} {fmt(s):>10} {fmt(a):>8}  {delta}", flush=True)
            print()
    print(f"WAVs and logs: {workdir}")
    sys.exit(1 if worse else 0)


if __name__ == "__main__":
    main()
