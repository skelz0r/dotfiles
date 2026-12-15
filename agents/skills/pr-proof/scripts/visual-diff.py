#!/usr/bin/env python3
"""Build a visual diff page for a pull request: per screen, a before/after
slider with pins on what changed, then the journey's steps and the files the
pull request touches, linked at its head commit.

Usage: visual-diff.py <spec.json> -o <output dir>

The spec lists the captures and pins; see the pr-proof skill, section 2.
The output dir gets index.html, img/ (captures copied) and, for each screen
with pins, <after stem>-pinned.png: the after capture with numbered boxes,
to attach to the proof comment in place of the plain one.
"""

import argparse
import html
import json
import shutil
import struct
import subprocess
import sys
from pathlib import Path

PIN_COLOR = "#d6336c"

LABELS = {
    "fr": {"before": "Avant", "after": "Après", "steps": "Parcours", "files": "Fichiers touchés",
           "expected": "Attendu", "seen": "Constaté", "passed": "OK", "failed": "Échec", "skipped": "Non joué",
           "drag": "Glisser pour comparer", "head": "au commit", "base": "depuis"},
    "en": {"before": "Before", "after": "After", "steps": "Journey", "files": "Files touched",
           "expected": "Expected", "seen": "Seen", "passed": "Passed", "failed": "Failed", "skipped": "Not run",
           "drag": "Drag to compare", "head": "at commit", "base": "from"},
}

STYLE = """
:root { color-scheme: light; --ink: #1f2328; --muted: #59636e; --line: #d1d9e0; --pin: PIN; }
* { box-sizing: border-box; }
body { margin: 0; font: 15px/1.5 system-ui, -apple-system, "Segoe UI", sans-serif; color: var(--ink); background: #f6f8fa; }
main { max-width: 1180px; margin: 0 auto; padding: 24px 16px 64px; }
header h1 { font-size: 22px; margin: 0 0 4px; }
header p { margin: 0; color: var(--muted); }
a { color: #0969da; }
section { background: #fff; border: 1px solid var(--line); border-radius: 8px; padding: 16px; margin-top: 20px; }
h2 { font-size: 17px; margin: 0 0 12px; }
.meta { color: var(--muted); font-size: 13px; }
.compare { position: relative; display: grid; border: 1px solid var(--line); border-radius: 6px; overflow: hidden; background: #fff; touch-action: pan-y; cursor: ew-resize; }
.compare > * { grid-area: 1 / 1; }
.compare img { width: 100%; display: block; align-self: start; user-select: none; -webkit-user-drag: none; }
.compare .before { align-self: stretch; background: #eaeef2; clip-path: inset(0 calc(100% - var(--position)) 0 0); z-index: 1; }
.compare .handle { z-index: 3; justify-self: start; width: 2px; margin-left: calc(var(--position) - 1px); background: var(--ink); box-shadow: 0 0 0 1px #fff; pointer-events: none; }
.compare .tag { z-index: 4; align-self: start; justify-self: start; margin: 8px; padding: 2px 8px; border-radius: 4px; font-size: 12px; font-weight: 600; background: rgba(31, 35, 40, .8); color: #fff; pointer-events: none; }
.compare .tag.right { justify-self: end; }
.pins { position: relative; z-index: 2; align-self: start; pointer-events: none; clip-path: inset(0 0 0 var(--position)); }
.pin-box { position: absolute; border: 2px solid var(--pin); border-radius: 4px; }
.pin-number { position: absolute; transform: translate(-50%, -50%); width: 24px; height: 24px; border-radius: 50%; background: var(--pin); color: #fff; font: 600 13px/24px system-ui, sans-serif; text-align: center; box-shadow: 0 0 0 2px #fff; }
input[type=range] { width: 100%; margin: 10px 0 0; }
.hint { color: var(--muted); font-size: 12px; text-align: center; }
ol.legend { margin: 12px 0 0; padding-left: 0; list-style: none; counter-reset: pin; }
ol.legend li { counter-increment: pin; display: grid; grid-template-columns: 28px 1fr; gap: 8px; margin: 6px 0; }
ol.legend li::before { content: counter(pin); width: 22px; height: 22px; border-radius: 50%; background: var(--pin); color: #fff; font-size: 12px; font-weight: 600; text-align: center; line-height: 22px; }
table { width: 100%; border-collapse: collapse; font-size: 14px; }
th, td { text-align: left; padding: 6px 8px; border-top: 1px solid var(--line); vertical-align: top; }
th { color: var(--muted); font-weight: 600; border-top: 0; }
.status { font-weight: 600; white-space: nowrap; }
.status.passed { color: #1a7f37; } .status.failed { color: #cf222e; } .status.skipped { color: var(--muted); }
.added { color: #1a7f37; } .deleted { color: #cf222e; }
td.num { text-align: right; white-space: nowrap; font-variant-numeric: tabular-nums; }
""".replace("PIN", PIN_COLOR)

SCRIPT = """
for (const compare of document.querySelectorAll('.compare')) {
  const range = compare.parentElement.querySelector('input[type=range]');
  const place = percent => {
    const clamped = Math.max(0, Math.min(100, percent));
    compare.style.setProperty('--position', clamped + '%');
    range.value = clamped;
  };
  range.addEventListener('input', () => place(Number(range.value)));
  const follow = event => {
    const bounds = compare.getBoundingClientRect();
    place((event.clientX - bounds.left) / bounds.width * 100);
  };
  compare.addEventListener('pointerdown', event => { compare.setPointerCapture(event.pointerId); follow(event); });
  compare.addEventListener('pointermove', event => { if (compare.hasPointerCapture(event.pointerId)) follow(event); });
}
"""


def die(message):
    sys.exit(f"visual-diff: {message}")


def image_size(path):
    data = path.read_bytes()
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return struct.unpack(">II", data[16:24])
    if data[:2] == b"\xff\xd8":
        index = 2
        while index < len(data):
            marker, length = data[index + 1], struct.unpack(">H", data[index + 2:index + 4])[0]
            if 0xC0 <= marker <= 0xCF and marker not in (0xC4, 0xC8, 0xCC):
                height, width = struct.unpack(">HH", data[index + 5:index + 9])
                return width, height
            index += 2 + length
    die(f"{path}: only PNG and JPEG captures are supported")


def pull_request(repo, number):
    fields = "title,url,headRefOid,baseRefOid,files"
    result = subprocess.run(["gh", "pr", "view", str(number), "-R", repo, "--json", fields],
                            capture_output=True, text=True)
    if result.returncode != 0:
        die(f"gh pr view {number} -R {repo} failed: {result.stderr.strip()}")
    return json.loads(result.stdout)


def pins_in_percent(screen, width, height):
    scale = width / screen["css_width"]
    for pin in screen.get("pins", []):
        x, y, w, h = (value * scale for value in pin["box"])
        if x < 0 or y < 0 or x + w > width + 1 or y + h > height + 1:
            die(f"pin '{pin['title']}' of '{screen['name']}' falls outside the after capture: "
                "full-page captures take document coordinates, viewport captures viewport ones")
        yield pin, (x / width * 100, y / height * 100, w / width * 100, h / height * 100), (x, y, w, h)


def number_font():
    if not shutil.which("fc-match"):
        die("fc-match (fontconfig) is required to find a font for the pin numbers")
    font = subprocess.run(["fc-match", "-f", "%{file}", "sans-serif:bold"], capture_output=True, text=True).stdout.strip()
    if not font or not Path(font).is_file():
        die("fc-match found no sans-serif font for the pin numbers")
    return font


def burn_pins(after, pins, scale, output):
    if not shutil.which("magick"):
        die("magick (ImageMagick) is required to draw the pins on the after capture")
    width, height = image_size(after)
    stroke = max(3, round(2 * scale))
    radius = max(12, round(12 * scale))
    draw = ["-font", number_font(), "-gravity", "center", "-pointsize", str(round(radius * 1.15))]
    for number, (_, _, (x, y, w, h)) in enumerate(pins, 1):
        draw += ["-fill", "none", "-stroke", PIN_COLOR, "-strokewidth", str(stroke),
                 "-draw", f"roundrectangle {x:.0f},{y:.0f} {x + w:.0f},{y + h:.0f} {stroke * 2},{stroke * 2}",
                 "-fill", PIN_COLOR, "-stroke", "white", "-strokewidth", str(max(2, stroke // 2)),
                 "-draw", f"circle {x:.0f},{y:.0f} {x + radius:.0f},{y:.0f}",
                 "-fill", "white", "-stroke", "none",
                 "-annotate", f"{x - width / 2:+.0f}{y - height / 2:+.0f}", str(number)]
    subprocess.run(["magick", str(after), *draw, str(output)], check=True)


def screen_section(screen, index, output, labels):
    before, after = Path(screen["before"]), Path(screen["after"])
    for capture in (before, after):
        if not capture.is_absolute() or not capture.is_file():
            die(f"capture must be an existing absolute path: {capture}")
    before_size, after_size = image_size(before), image_size(after)
    if before_size[0] != after_size[0]:
        print(f"visual-diff: '{screen['name']}' before is {before_size[0]} px wide, after {after_size[0]} px: "
              "capture both at the same viewport and device scale", file=sys.stderr)
    images = output / "img"
    copies = []
    for capture, side in ((before, "before"), (after, "after")):
        target = images / f"{index}-{side}{capture.suffix.lower()}"
        shutil.copyfile(capture, target)
        copies.append(target.relative_to(output).as_posix())
    width, height = after_size
    pins = list(pins_in_percent(screen, width, height))
    if pins:
        burn_pins(after, pins, width / screen["css_width"], output / f"{after.stem}-pinned.png")
    boxes = "".join(
        f'<div class="pin-box" style="left:{x:.2f}%;top:{y:.2f}%;width:{w:.2f}%;height:{h:.2f}%"></div>'
        f'<div class="pin-number" style="left:{x:.2f}%;top:{y:.2f}%">{number}</div>'
        for number, (_, (x, y, w, h), _) in enumerate(pins, 1))
    legend = "".join(
        f"<li><div><strong>{html.escape(pin['title'])}</strong>"
        + (f"<br>{html.escape(pin['note'])}" if pin.get("note") else "") + "</div></li>"
        for pin, _, _ in pins)
    viewport = f' <span class="meta">{html.escape(screen["viewport"])}</span>' if screen.get("viewport") else ""
    return f"""
<section>
  <h2>{html.escape(screen['name'])}{viewport}</h2>
  <div>
    <div class="compare" style="--position: 0%">
      <img class="after" src="{copies[1]}" alt="{labels['after']}: {html.escape(screen['name'])}">
      <div class="before"><img src="{copies[0]}" alt="{labels['before']}: {html.escape(screen['name'])}"></div>
      <div class="pins" style="aspect-ratio: {width} / {height}">{boxes}</div>
      <div class="handle"></div>
      <span class="tag">{labels['before']}</span>
      <span class="tag right">{labels['after']}</span>
    </div>
    <input type="range" min="0" max="100" step="0.5" value="0" aria-label="{labels['drag']}">
    <p class="hint">{labels['drag']}</p>
  </div>
  {f'<ol class="legend">{legend}</ol>' if legend else ''}
</section>"""


def steps_section(steps, labels):
    if not steps:
        return ""
    rows = "".join(
        f"<tr><td>{html.escape(step['title'])}</td><td>{html.escape(step.get('expected', ''))}</td>"
        f"<td>{html.escape(step.get('seen', ''))}</td>"
        f"<td class=\"status {step['status']}\">{labels[step['status']]}</td></tr>"
        for step in steps)
    return f"""
<section>
  <h2>{labels['steps']}</h2>
  <table><tr><th></th><th>{labels['expected']}</th><th>{labels['seen']}</th><th></th></tr>{rows}</table>
</section>"""


def files_section(repo, pr, labels):
    head = pr["headRefOid"]
    files = sorted(pr["files"], key=lambda file: -(file["additions"] + file["deletions"]))
    base = pr["baseRefOid"]
    rows = "".join(
        f'<tr><td><a href="https://github.com/{repo}/blob/{base if file["changeType"] == "DELETED" else head}/'
        f'{html.escape(file["path"])}">{html.escape(file["path"])}</a></td>'
        f'<td class="num added">+{file["additions"]}</td><td class="num deleted">−{file["deletions"]}</td></tr>'
        for file in files)
    return f"""
<section>
  <h2>{labels['files']} ({len(files)})</h2>
  <table>{rows}</table>
</section>"""


def validate(spec):
    for key in ("repo", "pr", "screens"):
        if key not in spec:
            die(f"spec lacks '{key}'")
    if spec.get("lang", "fr") not in LABELS:
        die(f"lang must be one of {', '.join(LABELS)}")
    for screen in spec["screens"]:
        for key in ("name", "before", "after", "css_width"):
            if key not in screen:
                die(f"screen {screen.get('name', '?')} lacks '{key}'")
        for pin in screen.get("pins", []):
            if len(pin.get("box", [])) != 4 or not pin.get("title"):
                die(f"each pin of '{screen['name']}' needs a title and a box [x, y, width, height] in CSS px")
    for step in spec.get("steps", []):
        if step.get("status") not in ("passed", "failed", "skipped") or not step.get("title"):
            die("each step needs a title and a status: passed, failed or skipped")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("spec", type=Path, help="JSON spec of the captures, pins and steps")
    parser.add_argument("-o", "--output", type=Path, required=True, help="output directory")
    arguments = parser.parse_args()
    spec = json.loads(arguments.spec.read_text())
    validate(spec)
    labels = LABELS[spec.get("lang", "fr")]
    pr = pull_request(spec["repo"], spec["pr"])
    output = arguments.output
    (output / "img").mkdir(parents=True, exist_ok=True)
    repo, head, base = spec["repo"], pr["headRefOid"], pr["baseRefOid"]
    screens = "".join(screen_section(screen, index, output, labels) for index, screen in enumerate(spec["screens"], 1))
    title = html.escape(spec.get("title") or pr["title"])
    page = f"""<!DOCTYPE html>
<html lang="{spec.get('lang', 'fr')}">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>Visual diff · {title}</title>
<style>{STYLE}</style>
</head>
<body>
<main>
<header>
  <h1>{title}</h1>
  <p><a href="{pr['url']}">{repo}#{spec['pr']}</a> · {labels['base']}
  <a href="https://github.com/{repo}/commit/{base}">{base[:9]}</a> {labels['head']}
  <a href="https://github.com/{repo}/commit/{head}">{head[:9]}</a></p>
</header>
{screens}
{steps_section(spec.get('steps', []), labels)}
{files_section(repo, pr, labels)}
</main>
<script>{SCRIPT}</script>
</body>
</html>
"""
    (output / "index.html").write_text(page)
    print(output / "index.html")
    for pinned in sorted(output.glob("*-pinned.png")):
        print(pinned)


if __name__ == "__main__":
    main()
