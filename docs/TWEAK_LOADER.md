# Tweak Loader

Tweak Loader is lara's contributor-facing, declarative tweak base. Open it from
**Tweaks → Tweak Loader** in the toolbar. It is app-local: recipes and imported
SnowBoard assets configure the loader's preview and theme browser, not
SpringBoard or other system processes.

## Recipe format (v1)

A tweak is a JSON document (≤ 32 KB):

```json
{
  "version": 1,
  "id": "example.ink",
  "name": "Ink",
  "author": "LaraKit",
  "summary": "Monochrome icons with a blue accent.",
  "params": [
    "@param:switch|grayscale|Monochrome|true",
    "@param:color|accent|Ink color|#4262DB"
  ]
}
```

- `id`: lowercase segments separated by `.` or `-` (e.g. `my.tweak`), up to 96 bytes.
- `name` / `author` / `summary`: single-line text (48 / 48 / 160 characters).
- `params`: 1–9 declarations using Cyanide's `@param:type|key|label|default` syntax.

Supported controls:

| Type | Key | Default / range |
| --- | --- | --- |
| `switch` | `dark`, `compact`, `hideLabels`, `grayscale`, `bounce` | `true` / `false` |
| `color` | `accent` | `#RRGGBB` |
| `slider` | `radius` | `0...30` (step `0.5`) |
| `slider` | `scale` | `0.3...1.5` (step `0.05`) |
| `slider` | `columns` | `2...6` (integer) |

Tweaks are evaluated in order: later enabled tweaks override only the settings
they declare. Imported tweaks start disabled and can be exported back to JSON.
Built-ins ship in `lara/classes/tweaks/RecipeLoader/LaraRecipes.json`; the
starter example is `LaraInk.json`.

## SnowBoard 2.0 compatibility

The loader reads/writes the icon preference subset used by SnowBoard 2.0
(`IconOptions.plist`): `CustomCornerRadiusEnabled` / `CustomCornerRadius`,
`CustomIconSizeEnabled` / `CustomIconSize`, and `HideLabels`. It can also import
a `.theme` folder or its `IconBundles` directory. PNG selection prefers
`<bundle-id>-large.png`, then `@3x`, `@2x`, and plain `<bundle-id>.png`.
Imports are validated (regular files, square PNG, ≤ 2048 px, ≤ 2 MiB each,
≤ 2048 icons, ≤ 48 MiB after resizing to 256 px) and stored in Application
Support; the original folder is never modified. Restore Cyanide Classic to
discard the imported set.

## Storage

- `Application Support/LaraRecipes/Library.json` — enabled tweaks and settings.
- `Application Support/LaraRecipes/Options.plist` — imported SnowBoard icon options.
- `Application Support/LaraRecipes/Theme.plist` — imported icon theme.

## Tests

`LaraRecipeTests.swift` is guarded by `LARA_RECIPE_TESTS` so it does not run in
the app target. It covers validation, load order/persistence, recipe import,
SnowBoard options, icon selection, theme import, and restore behavior.

Credits: `@param` parsing uses Cyanide's `JSTweakParams` (AGPL-3.0); SnowBoard
2.0 preference/theme compatibility is based on SparkDev's SnowBoard 2.0.6
package format.
