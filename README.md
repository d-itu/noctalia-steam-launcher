# Noctalia Steam Launcher

A Noctalia launcher provider for searching and launching installed Steam games.

## Requirements

- Noctalia with plugin API 53 or newer.
- A native Steam client, or Flatpak Steam with the `flatpak` command available
  to launch games.
- `dd` to read `appinfo.vdf` files larger than 4 MiB.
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
  as `steam_app_<AppID>.png` symlinks in the user hicolor icon theme so Noctalia
  can find them by AppID. Disabling this setting removes the generated hicolor
  icons and their symlinks without touching user-provided icons.

## Development

Install `luau-lsp` and StyLua. Place Noctalia's Luau type definitions in the
repository root as `noctalia.d.luau`. This file is not tracked by version control.

Run these commands from the repository root to check types, lint, and verify formatting:

```sh
luau-lsp analyze --platform=standard --definitions=@noctalia=noctalia.d.luau launcher.luau lib/*.luau
stylua --check .
```

To apply formatting, run `stylua --syntax Luau launcher.luau lib/*.luau`.
