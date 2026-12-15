#!/usr/bin/env python3
"""Makes Modulo's app icon for every platform from one drawing,
assets/icon/modulo.svg, so that it changes in one place.

    python -m pip install pillow pycairo svgelements
    python tool/make_icons.py

It writes, under the app folder:

- Windows: windows/runner/resources/app_icon.ico, 16 to 256 px, which
  the runner's resources build into modulo.exe.
- Android: the adaptive launcher icon's layers (foreground, and the
  monochrome one Android 13 tints for themed icons) and its background
  color, the plain icon older Androids show, and the white silhouette
  the playback notification puts in the status bar.
- iOS: Runner/Assets.xcassets/AppIcon.appiconset, the one 1024 px
  picture Xcode makes every size from, square and opaque, since iOS
  rounds the corners itself. The SideStore source shows it too.
- macOS: Runner/Assets.xcassets/AppIcon.appiconset, 16 to 1024 px, on
  Apple's grid, with its shadow.
- Linux: linux/packaging/icons, the hicolor theme's sizes and the
  drawing itself, which the bundle carries for its window and its
  desktop entry.
- Web: web/favicon.svg and favicon.png for the browser's tab, and in
  web/icons the icons a browser installs the web app with, maskable ones
  among them, and the one iOS puts on the home screen.

The drawing has two parts the script finds by id: "tile", the square
behind, and "mark", the % on it. The script draws paths and basic shapes
in flat colors, and nothing else: no gradients, clips, masks, text or
filters.
"""
import copy
import io
import json
import struct
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

try:
    import cairo
    from PIL import Image, ImageFilter
    from svgelements import (SVG, Close, CubicBezier, Line, Move,
                             QuadraticBezier, Shape)
    from svgelements import Path as SvgPath
except ImportError as missing:
    sys.exit(f'{missing}. Install what the script needs with:\n'
             '    python -m pip install pillow pycairo svgelements')

APP = Path(__file__).resolve().parent.parent
SOURCE = APP / 'assets' / 'icon' / 'modulo.svg'
APPLICATION_ID = 'com.modulomusic.modulo'

SVG_NS = 'http://www.w3.org/2000/svg'
ET.register_namespace('', SVG_NS)

# Android's adaptive icon is drawn on 108 dp, of which a launcher shows
# the middle 72 dp, cut to its own shape. The tile, were it drawn, would
# span this much of the 108: the mark comes out as large on the launcher
# as it is on the tile, less a little, so a circle does not crowd it.
ADAPTIVE_TILE_DP = 64

ANDROID_DENSITIES = {'mdpi': 1, 'hdpi': 1.5, 'xhdpi': 2, 'xxhdpi': 3,
                     'xxxhdpi': 4}


class Drawing:
    """The source drawing, and versions of it as SVG text."""

    def __init__(self, path):
        self.root = ET.parse(path).getroot()
        x, y, w, h = (float(v) for v in self.root.get('viewBox').split())
        self.box = (x, y, w, h)
        self.tile_color = self._find('tile').get('fill')

    def _find(self, wanted):
        for element in self.root.iter():
            if element.get('id') == wanted:
                return element
        sys.exit(f'{SOURCE} has no element with id="{wanted}"')

    def svg(self, *, tile=True, fill=None, span=1.0, around=None):
        """The drawing, with or without its tile, the mark in `fill` if
        given. Its box (the tile's square) takes up `span` of the picture
        across, centered, or, given `around`, the mark itself does."""
        root = copy.deepcopy(self.root)
        for parent in root.iter():
            for child in list(parent):
                if child.get('id') == 'tile' and not tile:
                    parent.remove(child)
        if fill is not None:
            for element in root.iter():
                if element.get('id') == 'mark' or (
                        element.get('fill') not in (None, 'none')
                        and element.get('id') != 'tile'):
                    element.set('fill', fill)
        if around is not None:
            x0, y0, x1, y1 = bbox(ET.tostring(root, encoding='unicode'))
            size = max(x1 - x0, y1 - y0) / around
            cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
            view = (cx - size / 2, cy - size / 2, size, size)
        else:
            x, y, w, h = self.box
            view = (x - (w / span - w) / 2, y - (h / span - h) / 2,
                    w / span, h / span)
        root.set('viewBox', ' '.join(f'{v:g}' for v in view))
        root.set('width', f'{view[2]:g}')
        root.set('height', f'{view[3]:g}')
        return ET.tostring(root, encoding='unicode')


def bbox(svg_text):
    return SVG.parse(io.StringIO(svg_text), reify=True).bbox()


def render(svg_text, size):
    """Draws the SVG on a transparent square `size` pixels across."""
    svg = SVG.parse(io.StringIO(svg_text), reify=True)
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, size, size)
    ctx = cairo.Context(surface)
    ctx.set_antialias(cairo.ANTIALIAS_BEST)
    ctx.scale(size / svg.width, size / svg.height)
    for element in svg.elements():
        if not isinstance(element, Shape):
            continue
        path = SvgPath(element)
        path.reify()
        path.approximate_arcs_with_cubics()
        _trace(ctx, path)
        fill, stroke = element.fill, element.stroke
        fills = fill is not None and fill.value is not None
        strokes = stroke is not None and stroke.value is not None
        ctx.set_fill_rule(
            cairo.FILL_RULE_EVEN_ODD
            if element.values.get('fill-rule') == 'evenodd'
            else cairo.FILL_RULE_WINDING)
        if fills:
            ctx.set_source_rgba(*_rgba(fill))
            ctx.fill_preserve() if strokes else ctx.fill()
        if strokes:
            ctx.set_source_rgba(*_rgba(stroke))
            ctx.set_line_width(element.implicit_stroke_width)
            ctx.set_line_cap({'round': cairo.LINE_CAP_ROUND,
                              'square': cairo.LINE_CAP_SQUARE}.get(
                element.values.get('stroke-linecap'), cairo.LINE_CAP_BUTT))
            ctx.set_line_join({'round': cairo.LINE_JOIN_ROUND,
                               'bevel': cairo.LINE_JOIN_BEVEL}.get(
                element.values.get('stroke-linejoin'), cairo.LINE_JOIN_MITER))
            ctx.stroke()
        ctx.new_path()
    surface.flush()
    # Cairo keeps its pixels premultiplied, blue first; Pillow does not.
    image = Image.frombuffer('RGBa', (size, size), bytes(surface.get_data()),
                             'raw', 'BGRa', surface.get_stride(), 1)
    return image.convert('RGBA')


def _rgba(color):
    return (color.red / 255, color.green / 255, color.blue / 255,
            color.alpha / 255)


def _trace(ctx, path):
    for segment in path:
        if isinstance(segment, Move):
            ctx.move_to(*segment.end)
        elif isinstance(segment, Line):
            ctx.line_to(*segment.end)
        elif isinstance(segment, CubicBezier):
            ctx.curve_to(*segment.control1, *segment.control2, *segment.end)
        elif isinstance(segment, QuadraticBezier):
            (sx, sy), (qx, qy), (ex, ey) = (segment.start, segment.control,
                                            segment.end)
            ctx.curve_to(sx + 2 / 3 * (qx - sx), sy + 2 / 3 * (qy - sy),
                         ex + 2 / 3 * (qx - ex), ey + 2 / 3 * (qy - ey),
                         ex, ey)
        elif isinstance(segment, Close):
            ctx.close_path()


def save_png(image, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    image.save(path, 'PNG', optimize=True)
    print(f'  {path.relative_to(APP)}')


def save_text(text, path):
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write(text)
    print(f'  {path.relative_to(APP)}')


def write_ico(images, path):
    """An .ico with a 32-bit bitmap for each size under 256, which every
    part of Windows reads, and a PNG for 256, as Windows has read since
    Vista."""
    blobs = []
    for image in images:
        if image.width >= 256:
            png = io.BytesIO()
            image.save(png, 'PNG', optimize=True)
            blobs.append(png.getvalue())
        else:
            blobs.append(_dib(image))
    out = struct.pack('<HHH', 0, 1, len(images))
    offset = 6 + 16 * len(images)
    for image, blob in zip(images, blobs):
        out += struct.pack('<BBBBHHII', image.width % 256, image.height % 256,
                           0, 0, 1, 32, len(blob), offset)
        offset += len(blob)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(out + b''.join(blobs))
    print(f'  {path.relative_to(APP)}')


def _dib(image):
    """A bitmap as an .ico holds one: rows bottom up, blue first, with an
    AND mask after it (twice the height in the header), set where the
    picture is clear, for whatever still ignores the alpha."""
    w, h = image.size
    header = struct.pack('<IiiHHIIiiII', 40, w, h * 2, 1, 32, 0, 0, 0, 0, 0, 0)
    flipped = image.transpose(Image.Transpose.FLIP_TOP_BOTTOM)
    pixels = flipped.tobytes('raw', 'BGRA')
    stride = (w + 31) // 32 * 4
    mask = bytearray(stride * h)
    alpha = flipped.getchannel('A').load()
    for y in range(h):
        for x in range(w):
            if alpha[x, y] == 0:
                mask[y * stride + x // 8] |= 0x80 >> (x % 8)
    return header + pixels + bytes(mask)


def windows(drawing):
    print('Windows')
    text = drawing.svg()
    sizes = (16, 20, 24, 32, 40, 48, 64, 256)
    write_ico([render(text, size) for size in sizes],
              APP / 'windows' / 'runner' / 'resources' / 'app_icon.ico')


def android(drawing):
    print('Android')
    res = APP / 'android' / 'app' / 'src' / 'main' / 'res'
    # Android 7 shows the icon as it is: the tile, with a little room.
    legacy = drawing.svg(span=44 / 48)
    foreground = drawing.svg(tile=False, span=ADAPTIVE_TILE_DP / 108)
    # Only its alpha counts: the system colors it to suit the wallpaper.
    monochrome = drawing.svg(tile=False, fill='#FFFFFF',
                             span=ADAPTIVE_TILE_DP / 108)
    # Status bar icons are white on clear, and fill 20 of their 24 dp.
    status = drawing.svg(tile=False, fill='#FFFFFF', around=20 / 24)
    for name, scale in ANDROID_DENSITIES.items():
        mipmap = res / f'mipmap-{name}'
        save_png(render(legacy, round(48 * scale)), mipmap / 'ic_launcher.png')
        save_png(render(foreground, round(108 * scale)),
                 mipmap / 'ic_launcher_foreground.png')
        save_png(render(monochrome, round(108 * scale)),
                 mipmap / 'ic_launcher_monochrome.png')
        save_png(render(status, round(24 * scale)),
                 res / f'drawable-{name}' / 'ic_stat_modulo.png')
    save_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<!-- Made by tool/make_icons.py from the tile in'
        ' assets/icon/modulo.svg. -->\n'
        '<resources>\n'
        f'    <color name="ic_launcher_background">{drawing.tile_color.upper()}'
        '</color>\n'
        '</resources>\n',
        res / 'values' / 'ic_launcher_background.xml')


def ios(drawing):
    print('iOS')
    folder = APP / 'ios' / 'Runner' / 'Assets.xcassets' / 'AppIcon.appiconset'
    # Xcode 14 and later make every size from this one picture. It must
    # have no transparency: iOS would show black where it is clear.
    name = 'app_icon_1024.png'
    icon = on_tile(drawing, drawing.svg(tile=False), 1024).convert('RGB')
    save_png(icon, folder / name)
    contents = {
        'images': [{'filename': name, 'idiom': 'universal',
                    'platform': 'ios', 'size': '1024x1024'}],
        'info': {'author': 'xcode', 'version': 1},
    }
    save_text(json.dumps(contents, indent=2) + '\n', folder / 'Contents.json')
    # Anything else there is an old size Xcode would warn about.
    for stale in folder.glob('*.png'):
        if stale.name != name:
            stale.unlink()
            print(f'  {stale.relative_to(APP)} (removed)')


def macos(drawing):
    print('macOS')
    folder = (APP / 'macos' / 'Runner' / 'Assets.xcassets'
              / 'AppIcon.appiconset')
    # Apple's grid: the tile is 824 of 1024, over a soft shadow.
    text = drawing.svg(span=824 / 1024)
    for size in (16, 32, 64, 128, 256, 512, 1024):
        icon = render(text, size)
        shadow = Image.new('RGBA', icon.size, (0, 0, 0, 0))
        shadow.putalpha(icon.getchannel('A').point(lambda a: a * 0.3))
        shadow = shadow.transform(
            icon.size, Image.Transform.AFFINE,
            (1, 0, 0, 0, 1, -size * 10 / 1024), Image.Resampling.BILINEAR)
        shadow = shadow.filter(ImageFilter.GaussianBlur(size * 10 / 1024))
        shadow.alpha_composite(icon)
        save_png(shadow, folder / f'app_icon_{size}.png')


def linux(drawing):
    print('Linux')
    hicolor = APP / 'linux' / 'packaging' / 'icons' / 'hicolor'
    # The tile is 112 of 128, as on GNOME's grid.
    text = drawing.svg(span=112 / 128)
    for size in (16, 24, 32, 48, 64, 128, 256, 512):
        save_png(render(text, size),
                 hicolor / f'{size}x{size}' / 'apps' / f'{APPLICATION_ID}.png')
    scalable = hicolor / 'scalable' / 'apps' / f'{APPLICATION_ID}.svg'
    save_text(text, scalable)


def on_tile(drawing, mark, size):
    """`mark`, an SVG, drawn over a square of the tile's color `size`
    pixels across, for platforms that cut the icon to a shape of their own
    and show no transparency."""
    image = Image.new('RGBA', (size, size), drawing.tile_color)
    image.alpha_composite(render(mark, size))
    return image


def web(drawing):
    print('Web')
    folder = APP / 'web'
    text = drawing.svg()
    save_text(text, folder / 'favicon.svg')
    save_png(render(text, 32), folder / 'favicon.png')
    # A maskable icon is cut to a shape of the browser's or the system's
    # choosing, from its middle 80%: the mark sits as on Android's
    # adaptive icon, on the tile's color.
    maskable = drawing.svg(tile=False, span=ADAPTIVE_TILE_DP / 108)
    for size in (192, 512):
        save_png(render(text, size), folder / 'icons' / f'Icon-{size}.png')
        save_png(on_tile(drawing, maskable, size),
                 folder / 'icons' / f'Icon-maskable-{size}.png')
    # iOS rounds the corners itself.
    save_png(on_tile(drawing, drawing.svg(tile=False), 180),
             folder / 'icons' / 'apple-touch-icon.png')


def main():
    drawing = Drawing(SOURCE)
    windows(drawing)
    android(drawing)
    ios(drawing)
    macos(drawing)
    linux(drawing)
    web(drawing)


if __name__ == '__main__':
    main()
