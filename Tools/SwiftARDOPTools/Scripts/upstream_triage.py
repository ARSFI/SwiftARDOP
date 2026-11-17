"""Lists dated upstream changes to classic ARDOP_Win files since 1.0.2.9 that are not
gated on experimental features.  Run from ~/Developer/Winlink/ARDOP:
    python3 -I <path>/upstream_triage.py
"""
import re, subprocess, sys, json
files = ["ARDOPprotocol.vb", "DemodulateDecode12K.vb", "EncodeModulate.vb", "FrameInfo.vb", "HostInterfaceNoIPWorks.vb", "Globals.vb"]
exp = re.compile(r"LabCapture|Guarded|guarded|Ofdm|OFDM|Ldpc|LDPC|Negotiat|negotiat|Reliable|reliable|HighLatitude|high-latitude|Nordic|MultiRate|multirate|Compact|compact|Capability|capability|DirectTurn|direct-turn|v55|ScanHold|scan hold|scan-hold|Tentative|tentative|FinalCw|final CW|end-of-call CW|CallReady|readiness|NEWCHANNEL|HIGHLATITUDE|Startup|startup|Probe|probe|Wide|wide|2400|RateFeedback|SmallPhy|Research|Experimental|experimental|soft combining|Soft|Mfsk|MFSK|protected|Protected|Accept|ACCEPT|Diversity|redundant", re.I)
out = []
for f in files:
    head = subprocess.run(["git", "show", f"HEAD:ARDOP_Win/{f}"], capture_output=True, text=True).stdout.splitlines()
    base = subprocess.run(["git", "show", f"bc11cb3:ARDOP_Win/{f}"], capture_output=True, text=True).stdout
    i = 0
    while i < len(head):
        m = re.match(r"\s*'\s*(2026-\d\d-\d\d):\s*(.*)", head[i])
        if m and m.group(1) >= "2026-07-21":
            date = m.group(1)
            block = [m.group(2)]
            j = i + 1
            while j < len(head) and re.match(r"\s*'", head[j]) and not re.match(r"\s*'\s*2026-", head[j]):
                block.append(re.sub(r"^\s*'\s?", "", head[j])); j += 1
            code = head[j:j + 14]
            text = " ".join(block)
            gated = bool(exp.search(text) or exp.search("\n".join(code)))
            # enclosing function
            fn = ""
            for k in range(i, -1, -1):
                fm = re.match(r"\s*(?:Public |Private |Friend |Protected )?(?:Shared |Overrides )?(?:Function|Sub|Property)\s+(\w+)", head[k])
                if fm: fn = fm.group(1); break
            fn_in_base = bool(re.search(r"(?:Function|Sub|Property)\s+" + re.escape(fn) + r"\b", base)) if fn else False
            out.append(dict(file=f, line=i + 1, date=date, fn=fn, fn_in_base=fn_in_base, gated=gated, text=text[:400], code="\n".join(code)))
            i = j
        else:
            i += 1
json.dump(out, open("/tmp/upstream_triage.json", "w"), indent=1)
tot = len(out); g = sum(o["gated"] for o in out); nb = sum((not o["gated"]) and (not o["fn_in_base"]) for o in out)
cand = [o for o in out if not o["gated"] and o["fn_in_base"]]
print(f"total {tot}; experimental-gated {g}; in functions new since 1.0.2.9 {nb}; classic candidates {len(cand)}")
for o in cand:
    print(f"{o['file']}:{o['line']} {o['date']} [{o['fn']}] {o['text'][:150]}")
