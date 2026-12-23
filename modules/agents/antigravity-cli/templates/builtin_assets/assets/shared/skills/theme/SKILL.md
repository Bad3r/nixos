---
name: theme
description: >-
  Create, customize, and package UI theme plugins (color palettes, syntax
  highlighting, and optional Home and Chat wallpapers). Use when the user types
  /theme or asks to create, make, customize, change, tune, or fix a UI theme,
  restyle how the app looks, pick custom colors, or add a Home or Chat
  wallpaper. Don't use for general plugin lifecycle (use plugin) or styling
  standalone web apps.
---

# Theme Plugins

UI themes are loaded from enabled global plugins under
`~/.gemini/config/plugins/` (see the `plugin` skill for plugin manifest fields,
name collisions, and lifecycle).

## Bundle Layout & Preset Registration

```text
~/.gemini/config/plugins/<dir>/
  plugin.json               # { "name": "<name>", "category": "themes", "description": "..." }
  themes/<id>.json          # JSONC, <= 64 KiB each; up to 32 per plugin (sorted by id)
  assets/<wallpaper>.svg    # optional wallpaper assets referenced by themes
```

- Within a plugin, duplicate `id` values keep only the first file loaded.
- Enabled plugin themes register in the preset list under `label`, scoped by
  `mode` (`"dark"` or `"light"`), so a paired Dark + Light theme may share one
  `label`. Within the same `mode`, a later enabled theme with the same `label`
  replaces the earlier one.
- Reserved built-in `label` values are ignored if declared by a plugin:
  - **Both modes:** `Default`, `Catppuccin`, `Everforest`, `Gruvbox Material`.
  - **Light:** `Default Light`, `Legacy Light`, `One Light`, `Solarized Light`.
  - **Dark:** `Default Dark`, `Legacy Dark`, `Dracula`, `Monokai`, `Nord`,
    `One Dark Pro`, `Solarized Dark`, `Tokyo Night`, `Vesper`.

## Theme Schema (`themes/<id>.json`)

Files are parsed as JSONC (comments and trailing commas allowed); unknown fields
are discarded.

```json
{
  "id": "<id>",
  "label": "<Display Label>",
  "mode": "dark",
  "seeds": {
    "background": "#rrggbb",
    "foreground": "#rrggbb",
    "primary": "#rrggbb"
  },
  "syntax": {},
  "wallpapers": {}
}
```

- **Metadata:** `id` defaults to the filename without `.json`; `label` defaults
  to `id`; `mode` is `"light"` (case-insensitive) or `"dark"` (default).
- **Core `seeds`** (opaque `#rgb` or `#rrggbb` only; `#rrggbbaa` and invalid
  values are dropped and fall back to mode defaults; drive derived UI tokens and
  synced custom theme seeds): `background`, `foreground`, `primary`,
  `primaryForeground`, `codeForeground`.
- **Extra `seeds`** (`#rgb`, `#rrggbb`, or `#rrggbbaa`; override surface and
  status tokens directly without entering synced custom seeds; `*Strong` keys
  apply when Strong contrast is on): `sidebar`, `card`, `homeGlow`, `border`,
  `cardBorder`, `link`, `success`, `warning`, `error`, `sidebarStrong`,
  `cardStrong`, `borderStrong`, `cardBorderStrong`. (`homeGlow`, `border*`, and
  `cardBorder*` render as translucent glows/hairlines and normally carry alpha.)
- **`syntax`** (optional Prism token overrides): `comment`, `punctuation`,
  `property`, `deleted`, `inserted`, `tag`, `constant`, `number`, `string`,
  `attrName`, `builtin`, `operator`, `variable`, `attrValue`, `keyword`,
  `function`, `className`, `regex`.
- **Token pairings & contrast:** body copy renders in `foreground` over
  `background` and `card`; primary controls render `primaryForeground` over
  `primary`; inline code, links, status badges, and code comments render
  `codeForeground`, `link`, `success`, `warning`, `error`, and `syntax.comment`
  over `background` and `card` (WCAG AA thresholds: `>= 4.5:1` for body and
  primary-control text, `>= 3:1` for accents and comments).

## Wallpapers & Surface Rendering

`wallpapers` is optional and accepts any subset of `home`, `chat`, and
`chatColumn`:

```json
{
  "home": {
    "src": "assets/<file>.svg",
    "rendering": "auto",
    "opacity": 1
  }
}
```

- **Resolution & validation:** `src` must be a relative path to a regular file
  contained inside the plugin directory (URLs, absolute paths, and symlinks
  resolving outside drop that surface). `rendering` accepts `"auto"` (default)
  or `"pixelated"` (nearest-neighbor `image-rendering: pixelated`); `opacity`
  accepts `(0, 1]` (default `1`); invalid `rendering` or `opacity` resets to its
  default.
- **Formats & size limits:**
  - `.svg` (`<= 512 KiB`): well-formed UTF-8 XML with root
    `<svg xmlns="http://www.w3.org/2000/svg">` and no DTD internal subset.
    Rendered solely via `<img src="data:image/svg+xml,...">` (browser secure
    image mode: scripts and external subresources are blocked; inline CSS
    `@keyframes` and `@media (prefers-reduced-motion: reduce)` run natively;
    `viewBox` and `preserveAspectRatio` control scaling).
  - `.webp` (including animated), `.png`, `.jpg`, `.jpeg` (`<= 4 MiB`). `.gif`
    is not supported.
- **`wallpapers.home`:** covers the Home view behind content (`object-cover`,
  centered) with a vertical fade mask into `background` (`100%` at `0–12%`,
  `60%` at `35%`, `25%` at `55%`, `7%` at `72%`, `0%` at `85–100%`). While
  loaded, Home hides the watermark logo and displays the greeting centered above
  the composer in a frosted pill, reverting automatically if the image fails to
  load.
- **`wallpapers.chat` & `wallpapers.chatColumn`:** `chat` covers the full
  conversation pane (`object-cover`, centered); because the pane's aspect ratio
  varies widely from wide landscape to narrow portrait as sidebars, side panels,
  and window splits change, `object-cover` can crop left/right or top/bottom
  edges. `chatColumn` layers above `chat`, anchored to the reading column's
  bounds (`3rem` wider than the text on each side) at any window width and
  shifting with conversation side panels; SVGs render with `object-fill`, so
  `preserveAspectRatio="none"` pins left/right edges while stretching raw
  coordinates horizontally (nested `<svg>` anchors or stretch-safe geometry
  avoid distortion), whereas `"xMidYMid slice"` preserves aspect ratio by
  cropping, and rasters use `object-cover`. Assistant prose, thinking rows, and
  tool rows sit directly over the wallpaper with no opaque bubble; fenced code
  blocks sit on translucent `bg-muted` (~4% tint), so chat wallpapers remain
  visible behind them; user prompts and the composer sit on `card`; Strong
  contrast adds a `55% background` veil over the chat wallpaper stack.

## Guiding the User

- **Before writing:** clarify any unspecified direction — mode (Dark, Light, or
  both), palette feel, and wallpaper preferences: which surfaces if any (none,
  Home, Chat, or both; leave unset unless requested or opted into), static vs.
  animated, and SVG vs. raster art (the `image-generator` subagent can produce
  photographic or painterly rasters). Invite a mood board, reference images,
  screenshots, or brand colors if the user has them, or render a quick visual
  palette/mood-board preview with `generative_ui` so they can react before
  writing the plugin.
- **After writing or editing:** plugin files refresh automatically, but the
  active theme is never switched on the user's behalf. Always guide them through
  applying it:
  1. Link the plugin as `[<Display Name>](customization://<dir>)` (using the
     install directory `<dir>`, not `plugin.json`'s `name`) and tell them to
     click **Apply** on the theme card under **Themes** (and open **New chat** /
     Home or a conversation to preview any wallpapers).
  2. Note they can switch themes or revert to `Default` anytime under
     **Settings > Appearance > Preset**.
