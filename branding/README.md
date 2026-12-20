# Branding

The Kinetic K identity from the Kryndev Brand Kit v1.0, copied as supplied (never redrawn, recolored or regenerated).
The SVG masters, geometry and colors are in the kit (`spec/geometry.md`, `spec/brand-tokens.json`).

| File | From the kit | SHA-256 | Used for |
| --- | --- | --- | --- |
| `Kryndev.icns` | `assets/macOS/Kryndev.icns` | `a9013bab5dfd3391b3057b2363d2fcfe99d08170a83f6f67f0dd2a2aa008ec0a` | The app icon (`CFBundleIconFile`) |
| `kryndev-horizontal-dark.png` | `assets/png/kryndev-horizontal-dark.png` | `0fe9132ac9028b82c7950004c9055c857119ecf1c28a4ba668ae7030a37c094c` | Start Page lockup, dark themes |
| `kryndev-horizontal-light.png` | `assets/png/kryndev-horizontal-light.png` | `0208f9a8857ded7a449f2c08f827c0440f51378941ea06f7fba5d2b990cea0d5` | Start Page lockup, light themes |

`scripts/build-app.sh` copies them into `Kryndev.app/Contents/Resources`. `BrandingTests` checks that they are still the
kit's files.
