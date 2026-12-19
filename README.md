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

- `excluded_app_types` (default: `["Tool"]`) hides entries by their Steam app type,
  case-insensitively. This hides Proton and Steam Linux Runtime by default.
  Set it to `[]` to disable type filtering. Entries with no known type are not
  hidden by this filter.
- `excluded_name_prefixes` (default: `[]`) optionally hides entries whose names
  start with any configured prefix, case-insensitively. This filter applies
  independently of `excluded_app_types`.
- `publish_hicolor_icons` (default: `true`) publishes generated Steam game icons
  as `steam_app_<AppID>.png` symlinks in the user hicolor icon theme, so noctalia
  can find them by app id.

