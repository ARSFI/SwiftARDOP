#!/usr/bin/env python3
"""Real-time ARQ sessions between ardopcf and SwiftARDOP over a shared audio device.

Both programs open the same loopback device (BlackHole 2ch mixes every output
into its input, so it behaves like one radio channel).  Two sessions run:

  swift-calls:   SwiftARDOP K1ABC calls ardopcf W1XYZ and sends N bytes.
  ardopcf-calls: ardopcf W1XYZ calls SwiftARDOP K1ABC and sends N bytes.

Data integrity is checked against the same byte pattern ardop-b2b uses.

Usage (from Tools/SwiftARDOPTools, after `swift build -c release`):
    Scripts/ardopcf_arq.py [--device "BlackHole 2ch"] [--uid BlackHole2ch_UID] [--bytes 300] [--bw 500MAX]
"""

import argparse
import os
import socket
import subprocess
import sys
import threading
import time

DEFAULT_ARDOPCF = os.path.expanduser("~/Developer/XCode/MacWinlink/Vendor/ardopcf/ardopcf")
PORT = 18525


def pattern(count):
    return bytes((i * 131 + 7) & 0xFF for i in range(count))


class ArdopcfHost:
    """Command (CR-terminated) and data (length-prefixed) connections to ardopcf."""

    def __init__(self, port):
        self.cmd = socket.create_connection(("127.0.0.1", port))
        self.data = socket.create_connection(("127.0.0.1", port + 1))
        self.cmd.settimeout(0.2)
        self.data.settimeout(0.2)
        self.lines = []
        self.received = bytearray()
        self.stop = False
        self.pending = b""
        self.dpending = b""
        threading.Thread(target=self._pump, daemon=True).start()

    def _pump(self):
        while not self.stop:
            for sock, attr in ((self.cmd, "pending"), (self.data, "dpending")):
                try:
                    chunk = sock.recv(65536)
                except (socket.timeout, OSError):
                    continue
                setattr(self, attr, getattr(self, attr) + chunk)
            while b"\r" in self.pending:
                line, self.pending = self.pending.split(b"\r", 1)
                text = line.decode(errors="replace")
                self.lines.append((time.time(), text))
                if not text.startswith("BUFFER"):
                    print(f"  ardopcf> {text}", flush=True)
            while len(self.dpending) >= 2:
                length = (self.dpending[0] << 8) | self.dpending[1]
                if len(self.dpending) < 2 + length:
                    break
                frame = self.dpending[2:2 + length]
                self.dpending = self.dpending[2 + length:]
                tag, payload = frame[:3], frame[3:]
                print(f"  ardopcf> data {tag.decode(errors='replace')} {len(payload)} bytes", flush=True)
                if tag == b"ARQ":
                    self.received += payload

    def send(self, command):
        self.cmd.sendall((command + "\r").encode())
        time.sleep(0.2)

    def send_data(self, payload):
        self.data.sendall(bytes([len(payload) >> 8, len(payload) & 0xFF]) + payload)

    def seen(self, text):
        return any(line.startswith(text) for _, line in self.lines)

    def close(self):
        self.stop = True
        time.sleep(0.3)
        self.cmd.close()
        self.data.close()


def start_ardopcf(ardopcf, device, logdir):
    os.makedirs(logdir, exist_ok=True)
    process = subprocess.Popen([ardopcf, "-G", "0", "-l", logdir, "-i", device, "-o", device, str(PORT)],
                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(2)
    host = ArdopcfHost(PORT)
    for command in ["INITIALIZE", "MYCALL W1XYZ", "GRIDSQUARE FN42", "PROTOCOLMODE ARQ", "LISTEN TRUE",
                    "CWID FALSE", "DRIVELEVEL 90"]:
        host.send(command)
    return process, host


def run_swift_calls(args, logdir):
    print(f"\n== SwiftARDOP K1ABC calls ardopcf W1XYZ, {args.bytes} bytes, {args.bw} ==", flush=True)
    process, host = start_ardopcf(args.ardopcf, args.device, logdir)
    host.send(f"ARQBW {args.bw}")
    try:
        peer = subprocess.run([args.tool, "peer", args.uid, "K1ABC", "W1XYZ", str(args.bytes), args.bw],
                              capture_output=True, text=True, timeout=args.bytes / 10 + 300)
        print("\n".join("  swift>  " + line for line in peer.stdout.splitlines() if "STATUS" not in line), flush=True)
        time.sleep(2)
        ok = bytes(host.received) == pattern(args.bytes) and host.seen("DISCONNECTED")
        print(f"RESULT swift-calls: {'MATCH' if ok else 'FAIL'} (ardopcf received {len(host.received)} of {args.bytes})")
        return ok
    finally:
        host.close()
        process.terminate()
        process.wait()


def run_ardopcf_calls(args, logdir):
    print(f"\n== ardopcf W1XYZ calls SwiftARDOP K1ABC, {args.bytes} bytes, {args.bw} ==", flush=True)
    process, host = start_ardopcf(args.ardopcf, args.device, logdir)
    host.send(f"ARQBW {args.bw}")
    if args.timeout:
        host.send(f"ARQTIMEOUT {args.timeout}")
    try:
        env = dict(os.environ, ARDOP_B2B_RECORD=os.path.join(logdir, "swift_capture.wav"))
        command = [args.tool, "hostpeer", args.device, "K1ABC"] if args.hostpeer else [args.tool, "peer", args.uid, "K1ABC"]
        peer = subprocess.Popen(command, stdout=subprocess.PIPE, text=True, env=env)
        time.sleep(3)
        host.send_data(pattern(args.bytes))
        host.send("ARQCALL K1ABC 10")
        deadline = time.time() + args.bytes / 10 + 300
        disconnect_sent = False
        while time.time() < deadline and peer.poll() is None:
            time.sleep(0.5)
            buffer_lines = [line for _, line in host.lines if line.startswith("BUFFER")]
            if not disconnect_sent and host.seen("CONNECTED") and buffer_lines and buffer_lines[-1] == "BUFFER 0" \
                    and any(line.startswith("NEWSTATE IDLE") for _, line in host.lines):
                host.send("DISCONNECT")
                disconnect_sent = True
        out, _ = peer.communicate(timeout=30)
        print("\n".join("  swift>  " + line for line in out.splitlines() if "STATUS" not in line), flush=True)
        result = [line for line in out.splitlines() if line.startswith("PEER RESULT")]
        received = int(result[0].split("received=")[1].split()[0]) if result else 0
        hexprefix = result[0].split("hex=")[1].strip() if result else ""
        ok = received == args.bytes and hexprefix == pattern(args.bytes)[:16].hex().upper()
        print(f"RESULT ardopcf-calls: {'MATCH' if ok else 'FAIL'} (SwiftARDOP received {received} of {args.bytes})")
        return ok
    finally:
        host.close()
        process.terminate()
        process.wait()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--ardopcf", default=DEFAULT_ARDOPCF)
    parser.add_argument("--tool", default=os.path.join(os.path.dirname(__file__), "..", ".build", "release", "ardop-b2b"))
    parser.add_argument("--device", default="BlackHole 2ch", help="ardopcf device name")
    parser.add_argument("--uid", default="BlackHole2ch_UID", help="SwiftARDOP device UID")
    parser.add_argument("--bytes", type=int, default=300)
    parser.add_argument("--bw", default="500MAX")
    parser.add_argument("--only", choices=["swift-calls", "ardopcf-calls"])
    parser.add_argument("--timeout", type=int, default=0, help="ARQTIMEOUT for ardopcf (0 = default)")
    parser.add_argument("--hostpeer", action="store_true", help="drive the answering SwiftARDOP station through host command lines")
    parser.add_argument("--logdir", default="/tmp/ardop-arq")
    args = parser.parse_args()
    results = []
    if args.only in (None, "swift-calls"):
        results.append(run_swift_calls(args, os.path.join(args.logdir, "swift-calls")))
    if args.only in (None, "ardopcf-calls"):
        results.append(run_ardopcf_calls(args, os.path.join(args.logdir, "ardopcf-calls")))
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
