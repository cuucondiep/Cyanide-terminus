"""Static checks for the Vietnamese UI supplement and release copy."""
import pathlib
import plistlib
import re
import xml.etree.ElementTree as ET

root = pathlib.Path(__file__).resolve().parents[3]
app = root / "Cyanide"
base = plistlib.loads((app / "Localization-vi.plist").read_bytes())["strings"]
overlay = app / "CyanideLocalizationOverlay-vi.plist"
xml = overlay.read_bytes()
strings = plistlib.loads(xml)["strings"]
assert len(ET.fromstring(xml).findall("./dict/dict/key")) == len(strings)
assert strings.keys().isdisjoint(base)
fmt = re.compile(r"%%|%[-+0#]*[0-9.*]*(?:hh|h|ll|l|q|L|z|t|j)?[@diuoxXfFeEgGaAcCsSp]")
edges = re.compile(r"^\s+|\s+$")
for en, vi in strings.items():
    assert en.strip() and vi.strip(), en
    assert fmt.findall(en) == fmt.findall(vi), en
    assert edges.findall(en) == edges.findall(vi), en
    assert en.count("\n") == vi.count("\n"), en
    assert not any(mark in vi for mark in ("⟦", "⟧", "\ufffd")), en

combined = base | strings
for key in (
    "See All Changes", "See This Version's Changes", "View Release",
    "What's New in %@", "No traffic history yet", "Vietnam Flag Overlay",
    "Close Cyanide and open it again, then run again.",
    "A new release of Cyanide is available.\n\nLatest: %@\nInstalled: %@",
    "\n\nWhat's new:\n%@",
    "\n\nUpdates ship as sideloadable IPAs on GitHub Releases.",
):
    assert combined[key] != key, key
impl = (app / "Localization/CyanideLanguage.m").read_text(encoding="utf8")
assert f'@"{overlay.stem}"' in impl
assert fmt.pattern in impl
workflow = (root / ".github/workflows/build.yml").read_text(encoding="utf8")
notes = workflow.split('cat > "$notes" <<EOF\n', 1)[1].split("\n          EOF", 1)[0]
assert all(s in notes for s in ("IPA chưa ký", "${VERSION}", "${GITHUB_RUN_NUMBER}",
                                "${GITHUB_SHA}", '$(basename "$IPA")'))
assert "`" not in notes and notes.count("$(") == 1
print(f"vi: {len(strings)} supplemental strings, {sum(bool(fmt.search(k)) for k in strings)} templates; release copy OK")
