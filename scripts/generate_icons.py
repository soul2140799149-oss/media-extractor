from __future__ import annotations

from pathlib import Path

from PIL import Image, ImageDraw


GREEN = "#4CAF50"
LIGHT_GREEN = "#A5D6A7"
WHITE = "#FFFFFF"


def draw_icon(size: int, maskable: bool = False) -> Image.Image:
    image = Image.new("RGB", (size, size), GREEN)
    draw = ImageDraw.Draw(image)
    margin = int(size * (0.24 if maskable else 0.19))
    top = int(size * (0.23 if maskable else 0.22))
    bottom = int(size * (0.67 if maskable else 0.68))
    radius = int(size * 0.07)
    draw.rounded_rectangle((margin, top, size - margin, bottom), radius=radius, fill=WHITE)

    circle_radius = int(size * 0.065)
    circle_x = margin + int(size * 0.17)
    circle_y = top + int(size * 0.15)
    draw.ellipse(
        (circle_x - circle_radius, circle_y - circle_radius, circle_x + circle_radius, circle_y + circle_radius),
        fill=GREEN,
    )
    draw.polygon(
        [
            (margin + int(size * 0.05), bottom - int(size * 0.06)),
            (margin + int(size * 0.22), top + int(size * 0.24)),
            (margin + int(size * 0.34), bottom - int(size * 0.12)),
            (margin + int(size * 0.43), top + int(size * 0.31)),
            (size - margin - int(size * 0.04), bottom - int(size * 0.06)),
        ],
        fill=LIGHT_GREEN,
    )

    center = size // 2
    arrow_top = int(size * 0.69)
    arrow_bottom = int(size * 0.88)
    width = max(5, int(size * 0.045))
    draw.line((center, arrow_top, center, arrow_bottom), fill=WHITE, width=width)
    draw.line(
        (center - int(size * 0.09), arrow_bottom - int(size * 0.08), center, arrow_bottom),
        fill=WHITE,
        width=width,
    )
    draw.line(
        (center + int(size * 0.09), arrow_bottom - int(size * 0.08), center, arrow_bottom),
        fill=WHITE,
        width=width,
    )
    return image


def main() -> None:
    destination = Path(__file__).resolve().parents[1] / "static" / "icons"
    destination.mkdir(parents=True, exist_ok=True)
    draw_icon(192).save(destination / "icon-192.png", format="PNG", optimize=True)
    draw_icon(512).save(destination / "icon-512.png", format="PNG", optimize=True)
    draw_icon(512, maskable=True).save(destination / "icon-maskable-512.png", format="PNG", optimize=True)
    draw_icon(180).save(destination / "apple-touch-icon.png", format="PNG", optimize=True)
    for path in sorted(destination.glob("*.png")):
        print(f"generated {path}")


if __name__ == "__main__":
    main()

