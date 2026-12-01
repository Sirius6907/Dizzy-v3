"""Generate the Android launcher icon set from assets/icon.png.

Why a script instead of `flutter_launcher_icons`: the pubspec config can only
express one `image_path`, and we need three different things from the same
artwork:

  * a legacy icon with transparent corners (opaque black corners look wrong
    in the task switcher and on launchers that do not mask),
  * an adaptive foreground whose plate is scaled into the 108dp grid so the
    metal frame survives circle and squircle masks,
  * a monochrome silhouette for Android 13+ themed icons.

Run after changing assets/icon.png:

    python tool/icons/generate_launcher_icons.py

Outputs (all overwritten, Android only):

    android/app/src/main/res/mipmap-*/ic_launcher.png
    android/app/src/main/res/mipmap-*/ic_launcher_round.png
    android/app/src/main/res/mipmap-*/ic_launcher_foreground.png
    android/app/src/main/res/mipmap-*/ic_launcher_monochrome.png
    android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml
    android/app/src/main/res/mipmap-anydpi-v26/ic_launcher_round.xml
    android/app/src/main/res/values/colors.xml

Geometry below was measured from the 1254x1254 master: the bright metal
border runs x 65..1189 and y 44..1170, i.e. a 1124x1126 rounded square with a
corner radius of roughly 270px. Keep these in sync if the artwork changes.
"""

from __future__ import annotations

import argparse
import os
from pathlib import Path

from PIL import Image, ImageChops, ImageDraw, ImageFilter

ROOT = Path(__file__).resolve().parents[2]
MASTER = ROOT / "assets" / "icon.png"
RES = ROOT / "android" / "app" / "src" / "main" / "res"

# Measured plate geometry in master pixels.
PLATE_LEFT = 65
PLATE_TOP = 44
PLATE_RIGHT = 1189
PLATE_BOTTOM = 1170
PLATE_RADIUS = 272

# A little breathing room past the metal border so the soft outer glow is not
# sliced by a hard edge.
MASK_PAD = 8
MASK_FEATHER = 5

# Adaptive icon grid: 108dp canvas, plate at 74/108 so the square's half
# diagonal (74 * 0.7071 = 52.3dp) stays inside the 54dp radius of a circle
# mask. 78dp would clip 2px at the very corners; 74 keeps it clean.
ADAPTIVE_PLATE_FRACTION = 74.0 / 108.0

# Legacy launcher icon sizes (mdpi .. xxxhdpi) and adaptive layer sizes.
LEGACY_SIZES = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
ADAPTIVE_SIZES = {"mdpi": 108, "hdpi": 162, "xhdpi": 216, "xxhdpi": 324, "xxxhdpi": 432}

# Background colour sampled from the plate edge; flat so any mask shape looks
# intentional and the foreground's transparent margin disappears.
BACKGROUND_HEX = "#0A0A0B"

SUPERSAMPLE = 4


def _mask_bbox() -> tuple[int, int, int, int]:
    return (
        PLATE_LEFT - MASK_PAD,
        PLATE_TOP - MASK_PAD,
        PLATE_RIGHT + MASK_PAD,
        PLATE_BOTTOM + MASK_PAD,
    )


def rounded_mask(
    size: tuple[int, int],
    bbox: tuple[float, float, float, float],
    radius: float,
    feather: float,
) -> Image.Image:
    """Antialiased rounded-rectangle mask (L mode) on a `size` canvas."""
    w, h = size
    big = Image.new("L", (w * SUPERSAMPLE, h * SUPERSAMPLE), 0)
    draw = ImageDraw.Draw(big)
    x0, y0, x1, y1 = (v * SUPERSAMPLE for v in bbox)
    draw.rounded_rectangle(
        (x0, y0, x1 - 1, y1 - 1),
        radius=radius * SUPERSAMPLE,
        fill=255,
    )
    small = big.resize(size, Image.LANCZOS)
    if feather > 0:
        small = small.filter(ImageFilter.GaussianBlur(feather))
    return small


def load_plate() -> Image.Image:
    """The artwork cropped to the plate, transparent outside the rounded edge."""
    src = Image.open(MASTER).convert("RGBA")
    src.putalpha(rounded_mask(src.size, _mask_bbox(), PLATE_RADIUS, MASK_FEATHER))
    x0, y0, x1, y1 = _mask_bbox()
    return src.crop((x0, y0, x1, y1))


def circular(image: Image.Image) -> Image.Image:
    """Legacy round icon: same plate, clipped to a circle."""
    w, h = image.size
    mask = Image.new("L", (w * SUPERSAMPLE, h * SUPERSAMPLE), 0)
    ImageDraw.Draw(mask).ellipse((0, 0, w * SUPERSAMPLE - 1, h * SUPERSAMPLE - 1), fill=255)
    mask = mask.resize((w, h), Image.LANCZOS)
    out = image.copy()
    alpha = ImageChops.multiply(out.getchannel("A"), mask)
    out.putalpha(alpha)
    return out


def place_centered(
    art: Image.Image, canvas_size: int, fraction: float
) -> Image.Image:
    """Scale `art` to `fraction` of the canvas and centre it on transparency."""
    target = max(1, round(canvas_size * fraction))
    scaled = art.resize((target, target), Image.LANCZOS)
    canvas = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    offset = (canvas_size - target) // 2
    canvas.alpha_composite(scaled, (offset, offset))
    return canvas


def script_silhouette(plate: Image.Image) -> Image.Image:
    """Extract the 'Dizzy' script as a white silhouette for themed icons.

    Two problems make a plain luminance threshold unusable: the plate carries
    a warm lighting gradient in the top-left, and the metal frame's inner rim
    is as bright as the script. So:

      1. a rounded-rect interior mask removes the frame (including its corner
         arcs, which a square crop would keep),
      2. a median filter kills the plate grain before any thresholding,
      3. a high-pass against a blurred copy keeps thin locally-bright strokes
         and drops the low-frequency lighting gradient.
    """
    w, h = plate.size
    inset = 90

    interior = Image.new("L", (w * SUPERSAMPLE, h * SUPERSAMPLE), 0)
    ImageDraw.Draw(interior).rounded_rectangle(
        (inset * SUPERSAMPLE, inset * SUPERSAMPLE,
         (w - inset) * SUPERSAMPLE - 1, (h - inset) * SUPERSAMPLE - 1),
        radius=(PLATE_RADIUS - inset) * SUPERSAMPLE,
        fill=255,
    )
    interior = interior.resize((w, h), Image.LANCZOS)

    lum = plate.convert("L").filter(ImageFilter.MedianFilter(size=9))
    background = lum.filter(ImageFilter.GaussianBlur(radius=36))
    high_pass = ImageChops.subtract(lum, background)

    # Ramp: below LO nothing, above HI fully opaque.
    lo, hi = 25, 80
    lut = [
        0 if v <= lo else 255 if v >= hi else round((v - lo) * 255 / (hi - lo))
        for v in range(256)
    ]
    alpha = ImageChops.multiply(high_pass.point(lut), interior)
    alpha = alpha.filter(ImageFilter.GaussianBlur(radius=0.8))

    silhouette = Image.new("RGBA", (w, h), (255, 255, 255, 0))
    silhouette.putalpha(alpha)

    # Crop to the ink and re-centre on a square so the caller can scale it.
    bbox = alpha.getbbox()
    if bbox is None:
        return silhouette
    ink = silhouette.crop(bbox)
    side = max(ink.size)
    square = Image.new("RGBA", (side, side), (255, 255, 255, 0))
    square.alpha_composite(
        ink, ((side - ink.width) // 2, (side - ink.height) // 2)
    )
    return square


def write_png(image: Image.Image, path: Path) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, "PNG", optimize=True)


def build(foreground_master: Image.Image, mono_master: Image.Image) -> None:
    plate = load_plate()
    legacy_master = place_centered(plate, 1024, 1.0)
    round_master = circular(legacy_master)

    for density, size in LEGACY_SIZES.items():
        out = RES / f"mipmap-{density}"
        write_png(legacy_master.resize((size, size), Image.LANCZOS), out / "ic_launcher.png")
        write_png(round_master.resize((size, size), Image.LANCZOS), out / "ic_launcher_round.png")

    for density, size in ADAPTIVE_SIZES.items():
        out = RES / f"mipmap-{density}"
        write_png(
            foreground_master.resize((size, size), Image.LANCZOS),
            out / "ic_launcher_foreground.png",
        )
        write_png(
            mono_master.resize((size, size), Image.LANCZOS),
            out / "ic_launcher_monochrome.png",
        )

    anydpi = RES / "mipmap-anydpi-v26"
    anydpi.mkdir(parents=True, exist_ok=True)
    for name in ("ic_launcher", "ic_launcher_round"):
        (anydpi / f"{name}.xml").write_text(
            '<?xml version="1.0" encoding="utf-8"?>\n'
            '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
            '    <background android:drawable="@color/ic_launcher_background" />\n'
            '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
            '    <monochrome android:drawable="@mipmap/ic_launcher_monochrome" />\n'
            '</adaptive-icon>\n',
            encoding="utf-8",
        )

    (RES / "values").mkdir(parents=True, exist_ok=True)
    (RES / "values" / "colors.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        "<resources>\n"
        f'    <color name="ic_launcher_background">{BACKGROUND_HEX}</color>\n'
        "</resources>\n",
        encoding="utf-8",
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--preview",
        type=Path,
        help="Write foreground/monochrome previews here and skip the res/ writes.",
    )
    args = parser.parse_args()

    plate = load_plate()
    foreground_master = place_centered(plate, 1024, ADAPTIVE_PLATE_FRACTION)
    mono = script_silhouette(plate)
    mono_master = place_centered(mono, 1024, 0.60)

    if args.preview:
        args.preview.mkdir(parents=True, exist_ok=True)
        foreground_master.save(args.preview / "foreground.png")
        # Preview the silhouette on the real background so it is judged in
        # context rather than on transparency.
        on_bg = Image.new("RGBA", (1024, 1024), BACKGROUND_HEX)
        on_bg.alpha_composite(mono_master)
        on_bg.convert("RGB").save(args.preview / "monochrome_on_bg.png")
        mono_master.save(args.preview / "monochrome.png")
        print(f"preview written to {args.preview}")
        return

    build(foreground_master, mono_master)
    print("android launcher icons written")


if __name__ == "__main__":
    os.chdir(ROOT)
    main()
