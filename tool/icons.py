#!/usr/bin/env python3
"""Generates every logo and app icon file from one drawing.

    python3 tool/icons.py

Needs rsvg-convert (librsvg) and ImageMagick 7 (`magick`). Run it from the
repo root after changing the drawing below, then commit what it wrote:

    docs/logo/        mark.svg, mark-small.svg, icon.svg, social-preview.png
    android/          adaptive icon vectors and the PNGs older Androids use
    linux/            runner/resources/app_icon.png (window icon)
    windows/ macos/ ios/   their icon sets
"""
import os
import subprocess
import tempfile

PINK, LIGHT, DARK, PAGE = '#E0436B', '#F28AA5', '#1C1D21', '#16171A'

# The mark, on a 512 x 512 canvas: an open book (hon, 本) with a ribbon marking the page.
# Each part is a list of drawing commands with absolute points.
LEFT = [('M', 248, 168), ('C', 206, 138, 146, 128, 84, 140), ('L', 84, 372),
        ('C', 146, 360, 206, 370, 248, 400), ('Z',)]
RIGHT = [('M', 264, 168), ('C', 306, 138, 366, 128, 428, 140), ('L', 428, 372),
         ('C', 366, 360, 306, 370, 264, 400), ('Z',)]
RIBBON = [('M', 356, 134), ('L', 390, 134), ('L', 390, 424), ('L', 373, 406), ('L', 356, 424), ('Z',)]
# Lines of text on the pages: x, y, width (16 tall, round ends).
LINES = [(116, 200, 104), (116, 240, 112), (116, 280, 90), (116, 320, 104),
         (290, 200, 52), (290, 240, 52), (290, 280, 40), (290, 320, 52)]
LINE_OPACITY = 0.28
CENTER = (256, 279)  # middle of the mark's bounding box (x 84-428, y 134-424)


def path(cmds, f=lambda x, y: (x, y)):
    out = []
    for c in cmds:
        if c[0] == 'Z':
            out.append('Z')
            continue
        pts = [f(c[i], c[i + 1]) for i in range(1, len(c), 2)]
        out.append(c[0] + ' '.join(f'{x:g},{y:g}' for x, y in pts))
    return ' '.join(out)


def pill(x, y, w, h=16, f=lambda x, y: (x, y), s=1.0):
    """A line of text: a w x h bar with round ends, through the transform f (which scales by s)."""
    r = h / 2
    ax, ay = f(x + r, y)
    bx, by = f(x + w - r, y + h)
    rr = round(r * s, 2)
    return f'M{ax:g},{ay:g} H{bx:g} A{rr:g},{rr:g} 0 0 1 {bx:g},{by:g} H{ax:g} A{rr:g},{rr:g} 0 0 1 {ax:g},{ay:g} Z'


def mark_svg(lines=True, colors=(PINK, LIGHT), scale=1.0, dy=0.0):
    """The mark as SVG elements, scaled around the canvas centre and centred vertically."""
    def f(x, y):
        return (256 + (x - CENTER[0]) * scale, 256 + (y - CENTER[1]) * scale + dy)
    body = f'<path d="{path(LEFT, f)}" fill="{colors[0]}"/><path d="{path(RIGHT, f)}" fill="{colors[1]}"/>'
    if lines:
        body += f'<g fill="{DARK}" opacity="{LINE_OPACITY}">' + ''.join(
            f'<path d="{pill(x, y, w, f=f, s=scale)}"/>' for x, y, w in LINES) + '</g>'
    return body + f'<path d="{path(RIBBON, f)}" fill="{colors[0]}"/>'


def svg(inner, w=512, h=512, view='0 0 512 512'):
    return f'<svg xmlns="http://www.w3.org/2000/svg" width="{w}" height="{h}" viewBox="{view}">{inner}</svg>\n'


def tile(radius=0.225, fill=DARK, inset=0.0):
    a, size = 512 * inset, 512 * (1 - 2 * inset)
    return f'<rect x="{a:g}" y="{a:g}" width="{size:g}" height="{size:g}" rx="{size * radius:g}" fill="{fill}"/>'


def write(p, text):
    os.makedirs(os.path.dirname(p), exist_ok=True)
    with open(p, 'w') as fh:
        fh.write(text)
    print('wrote', p)


def render(svg_text, size, out, flatten=None):
    """SVG text to a PNG of size x size, without metadata."""
    os.makedirs(os.path.dirname(out), exist_ok=True)
    with tempfile.NamedTemporaryFile('w', suffix='.svg', delete=False) as t:
        t.write(svg_text)
    try:
        raw = out + '.raw.png'
        subprocess.run(['rsvg-convert', '-w', str(size), '-h', str(size), '-o', raw, t.name], check=True)
        cmd = ['magick', raw]
        if flatten:
            cmd += ['-background', flatten, '-alpha', 'remove', '-alpha', 'off']
        subprocess.run(cmd + ['-strip', '-define', 'png:exclude-chunks=date,time', out], check=True)
        os.remove(raw)
    finally:
        os.remove(t.name)
    print('wrote', out, f'({size}px)')


def icon_svg(size):
    """App icon on a rounded dark tile; tiny sizes drop the page lines."""
    return svg(tile() + mark_svg(lines=size > 40, scale=0.86))


def android_vector(mono=False):
    # Adaptive icons are 108 x 108 dp; launchers may crop to a 66 dp circle, so the mark stays within it.
    s = 42 / 360  # the book is square-cornered: smaller than a round mark to clear the circle

    def f(x, y):
        return (round(54 + (x - CENTER[0]) * s, 2), round(54 + (y - CENTER[1]) * s, 2))
    if mono:
        paths = (f'    <path android:fillColor="#FFFFFFFF" android:pathData="{path(LEFT, f)}" />\n'
                 f'    <path android:fillColor="#FFFFFFFF" android:pathData="{path(RIGHT, f)}" />\n'
                 f'    <path android:fillColor="#FFFFFFFF" android:pathData="{path(RIBBON, f)}" />\n')
    else:
        lines = ' '.join(pill(x, y, w, f=f, s=s) for x, y, w in LINES)
        paths = (f'    <path android:fillColor="{PINK}" android:pathData="{path(LEFT, f)}" />\n'
                 f'    <path android:fillColor="{LIGHT}" android:pathData="{path(RIGHT, f)}" />\n'
                 f'    <path android:fillColor="{DARK}" android:fillAlpha="{LINE_OPACITY}" android:pathData="{lines}" />\n'
                 f'    <path android:fillColor="{PINK}" android:pathData="{path(RIBBON, f)}" />\n')
    return ('<?xml version="1.0" encoding="utf-8"?>\n'
            '<!-- Generated by tool/icons.py -->\n'
            '<vector xmlns:android="http://schemas.android.com/apk/res/android"\n'
            '    android:width="108dp"\n    android:height="108dp"\n'
            '    android:viewportWidth="108"\n    android:viewportHeight="108">\n' + paths + '</vector>\n')


def social_svg():
    w, h = 1280, 640
    icon = f'<g transform="translate(150,170) scale(0.586)">{tile() + mark_svg(scale=0.86)}</g>'
    glow = ('<defs><radialGradient id="g" cx="0.28" cy="0.5" r="0.6"><stop offset="0" stop-color="#E0436B" stop-opacity=".22"/>'
            '<stop offset="1" stop-color="#E0436B" stop-opacity="0"/></radialGradient></defs>'
            f'<rect width="{w}" height="{h}" fill="{PAGE}"/><rect width="{w}" height="{h}" fill="url(#g)"/>')
    text = ('<text x="510" y="300" font-family="Noto Sans" font-weight="700" font-size="104" fill="#ECEDEF" letter-spacing="-2">Hon</text>'
            '<text x="514" y="370" font-family="Noto Sans" font-size="34" fill="#B0B4BD">A reader for your manga and comics.</text>'
            '<text x="514" y="418" font-family="Noto Sans" font-size="34" fill="#B0B4BD">Local first. Your rules only.</text>')
    return svg(glow + icon + text, w, h, f'0 0 {w} {h}')


def main():
    if not os.path.exists('pubspec.yaml'):
        raise SystemExit('Run this from the repo root.')

    # Masters
    write('docs/logo/mark.svg', svg(mark_svg(dy=0)))
    write('docs/logo/mark-small.svg', svg(mark_svg(lines=False)))
    write('docs/logo/icon.svg', icon_svg(512))
    with tempfile.TemporaryDirectory() as t:
        p = os.path.join(t, 'social.svg')
        with open(p, 'w') as fh:
            fh.write(social_svg())
        subprocess.run(['rsvg-convert', '-w', '1280', '-h', '640', '-o', 'docs/logo/social-preview.png', p], check=True)
        subprocess.run(['magick', 'docs/logo/social-preview.png', '-strip', 'docs/logo/social-preview.png'], check=True)
        print('wrote docs/logo/social-preview.png')

    # Android: adaptive icon (API 26+) and legacy bitmaps (API 24-25)
    res = 'android/app/src/main/res'
    write(f'{res}/drawable/ic_launcher_foreground.xml', android_vector())
    write(f'{res}/drawable/ic_launcher_monochrome.xml', android_vector(mono=True))
    for d, s in {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192}.items():
        render(svg(tile(radius=0.2, inset=0.04) + mark_svg(scale=0.8)), s, f'{res}/mipmap-{d}/ic_launcher.png')

    # Linux window icon, installed next to the app (linux/CMakeLists.txt)
    render(icon_svg(256), 256, 'linux/runner/resources/app_icon.png')

    # Windows
    with tempfile.TemporaryDirectory() as t:
        pngs = []
        for s in (16, 24, 32, 48, 64, 128, 256):
            p = os.path.join(t, f'{s}.png')
            render(icon_svg(s), s, p)
            pngs.append(p)
        subprocess.run(['magick', *pngs, 'windows/runner/resources/app_icon.ico'], check=True)
        print('wrote windows/runner/resources/app_icon.ico')

    # macOS: rounded tile with the standard transparent margin
    mac = 'macos/Runner/Assets.xcassets/AppIcon.appiconset'
    for s in (16, 32, 64, 128, 256, 512, 1024):
        render(svg(tile(inset=0.098) + mark_svg(lines=s > 40, scale=0.69)), s, f'{mac}/app_icon_{s}.png')

    # iOS: full square without transparency; iOS rounds the corners itself
    ios = 'ios/Runner/Assets.xcassets/AppIcon.appiconset'
    for name in sorted(os.listdir(ios)):
        if name.endswith('.png'):
            base, mult = name[len('Icon-App-'):-len('.png')].split('@')
            s = round(float(base.split('x')[0]) * int(mult[0]))
            render(svg(f'<rect width="512" height="512" fill="{DARK}"/>' + mark_svg(lines=s > 40, scale=0.86)), s,
                   f'{ios}/{name}', flatten=DARK)


if __name__ == '__main__':
    main()
