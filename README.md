# Noctalia Steam Launcher

A Noctalia launcher provider for searching and launching installed Steam games.

## Requirements

- Noctalia with plugin API 53 or newer.
- A native Steam client, or Flatpak Steam with the `flatpak` command available
  to launch games.
- `unzip` to extract Linux shortcut icon ZIP files.
- `ln` and `readlink` to publish generated icons in the user hicolor icon theme
  when that setting is enabled.
- ImageMagick's `magick` command to convert BMP/DIB layers from ICO files into
  hicolor PNG icons.

## Settings

- set `excluded_name_prefixes` to hide matched items. Proton and Linux runtime
  installations are hidden by default.

