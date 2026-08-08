#!/usr/bin/env python3
"""Generate the compact 16x16 CJK font used by the bare-metal VGA UI."""

from __future__ import annotations

import re
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "software/channel_runtime/channel_runtime.c"
OUTPUT = ROOT / "software/channel_runtime/generated/chinese_font_16.h"
FONT = Path(r"C:\Windows\Fonts\simhei.ttf")


def render(character: str, font: ImageFont.FreeTypeFont) -> list[int]:
    image = Image.new("L", (16, 16), 0)
    draw = ImageDraw.Draw(image)
    box = draw.textbbox((0, 0), character, font=font)
    width = box[2] - box[0]
    height = box[3] - box[1]
    x = (16 - width) // 2 - box[0]
    y = (16 - height) // 2 - box[1]
    draw.text((x, y), character, font=font, fill=255)
    rows = []
    for row in range(16):
        bits = 0
        for column in range(16):
            if image.getpixel((column, row)) >= 80:
                bits |= 1 << (15 - column)
        rows.append(bits)
    return rows


def main() -> None:
    source = SOURCE.read_text(encoding="utf-8")
    characters = sorted(set(re.findall(r"[\u4e00-\u9fff]", source)))
    font = ImageFont.truetype(str(FONT), 16)
    lines = [
        "#ifndef CHINESE_FONT_16_H",
        "#define CHINESE_FONT_16_H",
        "#include <stdint.h>",
        "struct chinese_glyph_16 { uint16_t codepoint; uint16_t rows[16]; };",
        f"#define CHINESE_FONT_16_COUNT {len(characters)}u",
        "static const struct chinese_glyph_16 chinese_font_16[] = {",
    ]
    for character in characters:
        rows = ", ".join(f"0x{value:04x}u" for value in render(character, font))
        lines.append(f"    {{0x{ord(character):04x}u, {{{rows}}}}}, /* {character} */")
    lines.extend(["};", "#endif", ""])
    OUTPUT.parent.mkdir(parents=True, exist_ok=True)
    OUTPUT.write_text("\n".join(lines), encoding="utf-8")
    print(f"generated {len(characters)} glyphs: {OUTPUT}")


if __name__ == "__main__":
    main()
