#!/usr/bin/env python3
"""Regenerates the phone launcher, splash and notification icons from the bird mark.

Run from app/:

    python3 tool/make_app_icons.py

Reads assets/brand/pengbao-source.png (the soft-edged art extracted from the
approved B2 sheet) and writes a clean, crisp assets/brand/pengbao.png plus the
Android (mipmap-*), iOS (AppIcon*, LaunchIcon*, LaunchImage*) and HarmonyOS
(AppScope/entry) icon resources. Needs Pillow and numpy.
"""
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw

APP = Path(__file__).resolve().parents[1]
ROOT = APP.parent
BRAND = APP / 'assets' / 'brand'
SOURCE = BRAND / 'pengbao-source.png'
MARK = BRAND / 'pengbao.png'
ANDROID = APP / 'android' / 'app' / 'src' / 'main' / 'res'
IOS = APP / 'ios' / 'Runner' / 'Assets.xcassets'
OHOS_SCOPE = APP / 'ohos' / 'AppScope' / 'resources' / 'base' / 'media'
OHOS_ENTRY = APP / 'ohos' / 'entry' / 'src' / 'main' / 'resources' / 'base' / 'media'

# Same palette as the launcher backgrounds and AppIconArt.
PALETTE = {
    'mist': (0x09, 0x0E, 0x10),
    'night': (0x10, 0x25, 0x37),
    'frost': (0xF1, 0xFB, 0xFF),
    'ink': (0x16, 0x1B, 0x21),
}
DENSITIES = {'mdpi': 1.0, 'hdpi': 1.5, 'xhdpi': 2.0, 'xxhdpi': 3.0, 'xxxhdpi': 4.0}
# Launcher geometry (fractions of the square).
ADAPTIVE_MARK = 0.49
LEGACY_MARK = 0.65
OHOS_MARK = 0.49
OHOS_START_MARK = 0.70
STAT_MARK = 0.92
IOS_MARK = 0.65


def clean_mark():
    """Returns the opaque, anti-aliased mark at 4x and its clean 1x canvas."""
    raw = np.asarray(Image.open(SOURCE).convert('RGBA'), dtype=np.float32)
    rgb, alpha = raw[..., :3], raw[..., 3]
    height, width = alpha.shape
    # The source alpha carries the glow/transparency of the sheet. Fill its
    # colour outward from the solid interior so a crisp alpha edge keeps the
    # mark's gradient instead of a dark halo.
    filled = alpha > 170
    color = rgb.copy()
    for _ in range(24):
        if filled.all():
            break
        for dy, dx in ((1, 0), (-1, 0), (0, 1), (0, -1)):
            shifted = np.roll(color, (dy, dx), (0, 1))
            shifted_filled = np.roll(filled, (dy, dx), (0, 1))
            if dy == 1:
                shifted_filled[0, :] = False
            elif dy == -1:
                shifted_filled[-1, :] = False
            if dx == 1:
                shifted_filled[:, 0] = False
            elif dx == -1:
                shifted_filled[:, -1] = False
            take = shifted_filled & ~filled
            color[take] = shifted[take]
            filled |= take
    scale = 4
    size = (width * scale, height * scale)
    up_alpha = np.asarray(
        Image.fromarray(alpha.astype(np.uint8)).resize(size, Image.BICUBIC), dtype=np.float32
    ) / 255.0
    transition = np.clip((up_alpha - 0.36) / (0.58 - 0.36), 0.0, 1.0)
    up_alpha = transition * transition * (3.0 - 2.0 * transition)
    up_color = np.asarray(Image.fromarray(color.astype(np.uint8)).resize(size, Image.BICUBIC))
    hi = Image.fromarray(
        np.dstack([up_color, np.round(up_alpha * 255).astype(np.uint8)]), 'RGBA'
    )
    clean = hi.resize((width, height), Image.LANCZOS)
    clean.save(MARK, optimize=True)
    return hi


def circle_mask(size, supersample=4):
    side = size * supersample
    mask = Image.new('L', (side, side), 0)
    ImageDraw.Draw(mask).ellipse((0, 0, side - 1, side - 1), fill=255)
    return mask.resize((size, size), Image.LANCZOS)


def compose(size, color, mark, ratio, *, badge=False, round_=False, transparent=False):
    canvas = Image.new('RGBA', (size, size), tuple(color) + (0 if transparent else 255,))
    if badge:
        canvas.paste(Image.new('RGBA', (size, size), (0, 0, 0, 255)), (0, 0), circle_mask(size))
    if round_:
        canvas.putalpha(circle_mask(size))
    mark_h = max(1, round(size * ratio))
    mark_w = max(1, round(mark_h * mark.width / mark.height))
    scaled = mark.resize((mark_w, mark_h), Image.LANCZOS)
    canvas.alpha_composite(scaled, ((size - mark_w) // 2, (size - mark_h) // 2))
    return canvas


def silhouette(size, mark, ratio):
    mark_h = max(1, round(size * ratio))
    mark_w = max(1, round(mark_h * mark.width / mark.height))
    alpha = mark.resize((mark_w, mark_h), Image.LANCZOS).getchannel('A')
    canvas = Image.new('RGBA', (size, size), (255, 255, 255, 0))
    layer = Image.new('RGBA', (mark_w, mark_h), (255, 255, 255, 255))
    layer.putalpha(alpha)
    canvas.alpha_composite(layer, ((size - mark_w) // 2, (size - mark_h) // 2))
    return canvas


def write_android(mark):
    for density, factor in DENSITIES.items():
        folder = ANDROID / f'mipmap-{density}'
        folder.mkdir(parents=True, exist_ok=True)
        px = round(48 * factor)
        # Adaptive layers: 108 dp canvas; the mark is 49% of it inside the black badge.
        adaptive = max(1, round(108 * factor))
        for name, color in PALETTE.items():
            suffix = '' if name == 'mist' else f'_{name}'
            compose(adaptive, (0, 0, 0), mark, ADAPTIVE_MARK, badge=True, transparent=True).save(
                folder / f'ic_launcher{suffix}_foreground.png', optimize=True
            )
            # Legacy square and round launchers: 48 dp, no badge.
            compose(px, color, mark, LEGACY_MARK).convert('RGB').save(
                folder / f'ic_launcher{suffix}.png', optimize=True
            )
            compose(px, color, mark, LEGACY_MARK, round_=True).save(
                folder / f'ic_launcher{suffix}_round.png', optimize=True
            )
        silhouette(adaptive, mark, ADAPTIVE_MARK).save(
            folder / 'ic_launcher_monochrome.png', optimize=True
        )
        icon = max(1, round(24 * factor))
        silhouette(icon, mark, STAT_MARK).save(
            ANDROID / f'drawable-{density}' / 'ic_stat_dsh.png', optimize=True
        )
    launch = ANDROID / 'drawable-nodpi'
    launch.mkdir(parents=True, exist_ok=True)
    compose(512, (0, 0, 0), mark, ADAPTIVE_MARK, badge=True, transparent=True).save(
        launch / 'launch_badge.png', optimize=True
    )


def write_ios(mark):
    for name, color in PALETTE.items():
        suffix = '' if name == 'mist' else name.capitalize()
        icon_set = IOS / f'AppIcon{suffix}.appiconset'
        compose(1024, color, mark, IOS_MARK).convert('RGB').save(
            icon_set / f'AppIcon{suffix}-1024.png', optimize=True
        )
        launch_set = IOS / f'LaunchIcon{name.capitalize()}.imageset'
        compose(512, color, mark, IOS_MARK).convert('RGB').save(
            launch_set / f'LaunchIcon{name.capitalize()}.png', optimize=True
        )
    launch_images = IOS / 'LaunchImage.imageset'
    for scale, suffix in ((1, ''), (2, '@2x'), (3, '@3x')):
        compose(88 * scale, (0, 0, 0), mark, 1.0, transparent=True).save(
            launch_images / f'LaunchImage{suffix}.png', optimize=True
        )


def write_ohos(mark):
    for folder in (OHOS_SCOPE, OHOS_ENTRY):
        folder.mkdir(parents=True, exist_ok=True)
    for name, color in PALETTE.items():
        suffix = '' if name == 'mist' else f'{name}_'
        Image.new('RGB', (1024, 1024), color).save(OHOS_SCOPE / f'{suffix}background.png', optimize=True)
        compose(1024, (0, 0, 0), mark, OHOS_MARK, transparent=True).save(
            OHOS_SCOPE / f'{suffix}foreground.png', optimize=True
        )
    # Base layered icon also lives in the entry module.
    Image.new('RGB', (1024, 1024), PALETTE['mist']).save(OHOS_ENTRY / 'background.png', optimize=True)
    compose(1024, (0, 0, 0), mark, OHOS_MARK, transparent=True).save(
        OHOS_ENTRY / 'foreground.png', optimize=True
    )
    compose(192, PALETTE['mist'], mark, OHOS_START_MARK).convert('RGB').save(
        OHOS_ENTRY / 'icon.png', optimize=True
    )
    compose(648, (0, 0, 0), mark, OHOS_START_MARK, transparent=True).save(
        OHOS_ENTRY / 'start_icon.png', optimize=True
    )


if __name__ == '__main__':
    mark = clean_mark()
    write_android(mark)
    write_ios(mark)
    write_ohos(mark)
    print(f'Wrote crisp icons from {SOURCE.relative_to(ROOT)}')
