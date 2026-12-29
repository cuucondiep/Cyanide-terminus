#!/usr/bin/env python3
"""8 GiB iPhones with a known KASLR squeeze jetsam hold a bounded share.

The Jetsam report on iPhone16,2 / 27.0.1 (24A446) showed Cyanide killed for
vm-pageshortage at ~6 GiB resident while squeeze() filled the whole app budget.
iPhone16,2 now uses the capped hold from Terminus PR #50, alongside the phones
already capped by commit 7627c3d. All other targets keep the default margin
and uncapped hold.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
SRC = ROOT / "Cyanide" / "terminus" / "sources" / "kaslr" / "kaslr_slide.c"
text = SRC.read_text()
bad = 0


def check(ok, what):
    global bad
    print(("ok   " if ok else "FAIL ") + what)
    bad += not ok


def body(head, end="\n}\n"):
    start = text.index(head)
    return text[start:text.index(end, start) + len(end)]


def shift_define(name):
    value, unit = re.search(
        rf"#define {name} \((\d+)[a-z]* << (\d+)\)", text).groups()
    return int(value) << int(unit)


MIB = 1 << 20
chunk = shift_define("SQ_CHUNK")
default_margin = shift_define("SQ_APP_MARGIN")
capped_hold = shift_define("SQ_CAPPED_HOLD")
capped_margin = shift_define("SQ_CAPPED_MARGIN")
check(chunk == 16 * MIB, "squeeze chunk is 16 MiB")
check(default_margin == 384 * MIB, "default margin stays 384 MiB")
check(capped_hold == 2048 * MIB, "capped hold is 2 GiB")
check(capped_margin == 640 * MIB, "capped margin is 640 MiB")

squeeze = body("static size_t squeeze(void)")
policy = body("static void squeeze_policy(const char *machine, uint64_t ram, size_t avail,")
capped = body("static size_t capped_hold(size_t cap)")
hold = body("static void squeeze_hold(void)")

# squeeze() keeps the upstream provider hook, then applies the knob override.
check("squeeze_policy(machine, ram, avail, &sq_app_margin, &sq_hold_max);" in squeeze,
      "squeeze applies squeeze_policy(machine, ram, avail, ...)")
check("if (sq_hold_max)\n\t\tsq_hold_max = capped_hold(sq_hold_max);" in squeeze,
      "policy cap is passed through capped_hold() for the Documents knob")

# Default assignment must reset both knobs every run before device matching.
check(re.search(r"\*margin = SQ_APP_MARGIN;\s*\*cap = 0;", policy),
      "squeeze_policy resets margin and cap before matching hw.machine")
pro16 = re.search(r'if \(strcmp\(machine, "iPhone16,1"\) == 0\) \{(.*?)\} else if',
                  policy, re.S).group(1)
check("*margin = 1536ull << 20;" in pro16,
      "iPhone16,1 keeps its 1536 MiB margin")
check("*cap" not in pro16, "iPhone16,1 keeps its uncapped hold")
capped_branch = re.search(r"else if \((.*?)\) \{\s*"
                          r"\*margin = SQ_CAPPED_MARGIN;\s*"
                          r"\*cap = SQ_CAPPED_HOLD;\s*\}",
                          policy, re.S).group(1)
machines = re.findall(r'strcmp\(machine, "([^"]+)"\)', capped_branch)
check("iPhone16,2" in machines, "iPhone16,2 enters the capped-hold branch")
check(set(machines) == {"iPhone16,2", "iPhone17,1", "iPhone17,2", "iPhone18,3"},
      "capped phones are iPhone16,2, iPhone17,1, iPhone17,2 and iPhone18,3")

# The cap is applied to sq_cap for the initial fill and every later grow.
check("if (sq_hold_max && sq_cap > (int)(sq_hold_max / SQ_CHUNK))\n"
      "\t\tsq_cap = (int)(sq_hold_max / SQ_CHUNK);" in squeeze,
      "sq_cap is clamped to the hold cap")
check("while (sq_n < sq_cap && os_proc_available_memory() > sq_app_margin + SQ_CHUNK)" in squeeze,
      "initial fill stops at sq_cap and keeps the margin")
check("avail > sq_app_margin + SQ_CHUNK && sq_n < sq_cap" in hold,
      "squeeze_hold stops growing at sq_cap")
check("sq_hold_max && !sustain_stop" in body("static void *sustain_thread(void *v)"),
      "capped phones use the gentler sustain walk")

# Documents/kslide_hold_mb still retunes any phone in the capped branch.
check('"%s/Documents/kslide_hold_mb"' in capped,
      "capped phones read Documents/kslide_hold_mb")
check("mb >= 256 && mb <= 4096" in capped, "knob range stays 256..4096 MiB")
check("return cap;" in capped, "knob overrides the default 2 GiB cap")

# What the clamp means for the reported phone: at most 128 chunks (2 GiB),
# versus ~6 GiB when it filled the default-margin app budget.
chunks = min(capped_hold // chunk, (6 * 1024 * MIB) // chunk + 1)
check(chunks == 128 and chunks * chunk == 2 * 1024 * MIB,
      "iPhone16,2 initial hold is at most 2 GiB")

sys.exit(bool(bad))
