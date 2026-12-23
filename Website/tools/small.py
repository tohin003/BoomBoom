#!/usr/bin/env python3
"""Smaller copies of public/shots and the films' first pictures, for srcset: public/small/<name>-<width>.webp. Needs Pillow.
Run it when a picture arrived or changed: python3 tools/small.py"""
from pathlib import Path
from PIL import Image

PUBLIC = Path(__file__).resolve().parent.parent / 'public'
WIDTHS = {'mac': (480, 960, 1440, 1920), 'windows': (480, 960, 1920), 'iphone': (240, 480, 800), 'android': (240, 480, 800)}
# The part of the height that is shown. In mac-home the song's name lies over the list behind the player bar.
KEPT = {'mac-home': 0.875}
(PUBLIC / 'small').mkdir(exist_ok=True)
for file in sorted([*(PUBLIC / 'shots').glob('*.webp'), *(PUBLIC / 'video').glob('*.webp')]):
    try:
        picture = Image.open(file).convert('RGBA')
    except OSError:
        print('not finished yet:', file.name)
        continue
    picture = picture.crop((0, 0, picture.width, round(picture.height * KEPT.get(file.stem, 1))))
    for width in WIDTHS.get(file.stem.split('-')[0], (480, 960, 1920)):
        width = min(width, picture.width)
        to = PUBLIC / 'small' / f'{file.stem}-{width}.webp'
        if to.exists() and to.stat().st_mtime > file.stat().st_mtime:
            continue
        picture.resize((width, round(picture.height * width / picture.width)), Image.LANCZOS).save(to, quality=80, method=6)
        print(to.name, round(to.stat().st_size / 1024), 'KB')
