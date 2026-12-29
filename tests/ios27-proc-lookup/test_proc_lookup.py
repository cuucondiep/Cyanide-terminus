#!/usr/bin/env python3
"""iPhone16,2 / 24A446 process lookup must not walk an unverified allproc.

The panic-full-2026-12-29-095826 report shows the Duo worker reading a
per-cpu zone address from the allproc fallback after a stale SpringBoard PID
hint missed the PID hash. The old allproc constant (0xfffffff00b31da48) has
no kernel code xrefs on the exact 24A446 image; the real LIST_HEAD is
0xfffffff00b364580, loaded by proc_iterate. Keep the verified address and
keep hash misses off the allproc path.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
KRW = ROOT / "Cyanide/terminus/sources/krw"
BACKEND = ROOT / "Cyanide/kexploit/terminus_backend.m"


def between(text, start, end):
    begin = text.index(start)
    return text[begin:text.index(end, begin)]


def main():
    offsets = (KRW / "offsets_24a94425.h").read_text(encoding="utf-8")
    block = between(offsets, "if (target == KRWDuoRemoteCallTarget24A446H18Phone16)",
                    "if (target == KRWDuoRemoteCallTarget24B156H18)")
    assert "offsets.allproc = UINT64_C(0xfffffff00b364580);" in block
    assert "offsets.allproc = UINT64_C(0xfffffff00b31da48);" not in block
    assert "offsets.pid_hash_descriptor = UINT64_C(0xfffffff00b3a4208);" in block

    backend = BACKEND.read_text(encoding="utf-8")
    anchor = between(backend, 'if (strcmp(identifier, "iphone16,1-24A446")',
                     'if (strcmp(identifier, "iphone19,2-24A446")')
    assert "return 0xfffffff00b364580ULL;" in anchor
    assert "0xfffffff00b31da48" not in anchor

    duo = (KRW / "duo_milestone.m").read_text(encoding="utf-8")
    by_pid = between(duo, "static BOOL RCResolveProcByPID(", "static BOOL RCResolveProcPairByPID(")
    guard = by_pid.index("if (o->pid_hash_descriptor != 0)")
    label = by_pid.index("allproc:")
    assert guard < label, "hash targets must return before the allproc walk"
    assert "return NO;" in by_pid[guard:label]
    assert by_pid.index("if (o->pid_hash_descriptor == 0) goto allproc;") < guard

    by_name = between(duo, "static BOOL RCResolveProcByName(", "void krw_duo_set_target_pid_hint")
    assert "if (!selfProc && o->allproc &&" in by_name, \
        "by-name lookup must walk from self before considering allproc"

    for path in (ROOT / "tools/terminus/device_profiles/allproc-anchors.json",
                 ROOT / "tools/terminus/device_profiles/iphone16,1-24a446.json"):
        text = path.read_text(encoding="utf-8")
        assert "0xfffffff00b31da48" not in text, f"stale allproc anchor in {path}"
        assert "0xfffffff00b364580" in text, f"verified allproc anchor missing in {path}"

    print("PASS: iPhone16,2/24A446 allproc is verified and PID-hash misses stay off it")


if __name__ == "__main__":
    main()
