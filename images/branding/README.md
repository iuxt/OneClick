# Cat icon

The orange tabby has three cinnamon stripes, small dot eyes and oversized cream
cheeks. The menu bar uses a two-line context menu and pointer. macOS tints
this monochrome template for light and dark backgrounds.

## Editing the artwork

- Edit `cat-mark.svg` for the color portrait. Keep the top-level group IDs
  `tabby`, `cheeks` and `face` in sync with the layer names in `Cat/AppIcon.icon/icon.json`.
- Edit `cat-mark-mono.svg` for the 20 pt menu bar template.
- Adjust the background, appearance variants and effects in Icon Composer.
  Regenerating the artwork replaces the SVG layers in `Cat/AppIcon.icon/Assets`
  and leaves the Icon Composer settings intact.

## Regenerating the assets

Install Cairo once on macOS with `brew install cairo`. From the repository root run

```sh
python3 -m venv .build/icon-tools
.build/icon-tools/bin/pip install cairosvg
.build/icon-tools/bin/python scripts/generate-icons.py
```

The exporter generates the Icon Composer layers, the standalone
`cat-app-icon.svg` used in the README, and vector PDFs for the settings
logo and menu bar. Xcode compiles the app icon directly from `AppIcon.icon`.
