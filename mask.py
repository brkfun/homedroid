"""Black out every on-screen text node that holds a secret.

usage: python3 mask.py <screenshot.png> <uiautomator.xml>
Secrets come from the environment (MASK_A, MASK_B) so they never sit on a command line.
"""
import os
import re
import sys
import xml.etree.ElementTree as ET

from PIL import Image, ImageDraw

png, xml = sys.argv[1], sys.argv[2]
secrets = [s for s in (os.environ.get("MASK_A", ""), os.environ.get("MASK_B", "")) if s]
boxes = []
try:
    root = ET.parse(xml).getroot()
except Exception as exc:  # no dump: keep nothing that could show a secret
    print("no ui dump (%s); removing the screenshot" % exc)
    os.remove(png)
    sys.exit(0)
for node in root.iter("node"):
    text = (node.get("text") or "") + " " + (node.get("content-desc") or "")
    if any(s in text for s in secrets):
        m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", node.get("bounds") or "")
        if m:
            boxes.append(tuple(int(v) for v in m.groups()))
img = Image.open(png).convert("RGB")
draw = ImageDraw.Draw(img)
for box in boxes:
    draw.rectangle(box, fill=(0, 0, 0))
img.save(png)
print("masked %d text node(s) in %s" % (len(boxes), os.path.basename(png)))
