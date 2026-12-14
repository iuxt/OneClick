# OneClick icon

The orange tabby has three cinnamon stripes, small dot eyes and oversized cream
cheeks. The menu bar uses a single silhouette with the stripes, eyes and nose
cut out so that macOS can tint it against light and dark backgrounds.

## Editing the artwork

- Edit `oneclick-mark.svg` for the color portrait. Keep the top-level group IDs
  `tabby`, `cheeks` and `face` in sync with the layer names in `OneClick/AppIcon.icon/icon.json`.
- Edit `oneclick-mark-mono.svg` for the 20 pt menu bar template.
- Adjust the background, appearance variants and effects in Icon Composer.
  Regenerating the artwork replaces the SVG layers in `OneClick/AppIcon.icon/Assets`
  and leaves the Icon Composer settings intact.

## Regenerating the assets

Install Cairo once on macOS with `brew install cairo`. From the repository root run

```sh
python3 -m venv .build/icon-tools
.build/icon-tools/bin/pip install cairosvg pillow
.build/icon-tools/bin/python scripts/generate-icons.py
```

The exporter generates the full-bleed layers for Icon Composer, a standalone
`oneclick-app-icon.svg` with a rounded porcelain tile, PNGs for the existing
AppIcon catalog, and vector PDFs for the settings logo and menu bar.
Inspect `preview.png`, `menu-bar-preview.png` and `.build/oneclick-icon-sizes.png`
after changing the artwork.
