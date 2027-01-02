<p align="center">
  <img src="assets/logo.png" alt="Doggy logo" width="280">
</p>

# doggy

Doggy is a GPU-accelerated, scriptable terminal emulator written in Odin. The
PTY layer, VT500 parser, cell grid, font atlas, instanced renderer, window
frontend, Lua configuration, and session daemon are all implemented in this
repository.

## Features

- Headless PTY and VT500 core (`src/pty`, `src/vt`, `src/grid`) with a packed
  16-byte cell, primary and alternate screens, scroll regions, and a ring
  buffer for scrollback.
- FreeType and HarfBuzz font loading, dynamic glyph atlas, per script
  fontconfig fallback faces for missing glyphs, and a single draw call
  instanced OpenGL 3.3 renderer (`src/render`, `shaders`).
- Native X11 and Wayland window backends (`src/window`). X11 uses GLX with an
  OpenGL 3.3 context and XIM input methods; Wayland uses xdg-shell, EGL with an
  OpenGL 3.3 context, xkbcommon key translation, pointer themes, CLIPBOARD via
  `wl_data_device`, PRIMARY via `zwp_primary_selection_device_manager_v1`,
  server side decoration control via `zxdg_decoration_manager_v1`,
  xdg_toplevel window controls, and `zwp_text_input_v3` input methods. The
  backend is selected automatically with X11 as fallback, or forced with
  `DOGGY_BACKEND`.
- UTF-8 text, wide characters, DEC line drawing charset, 256-color and 24-bit
  TrueColor, underline styles, strikethrough and overline.
- Block elements and shades, including the legacy upper and right block
  characters used by cava, are drawn as exact cell geometry so bars tile
  without seams.
- DA1, DA2, and XTGETTCAP replies advertising TrueColor, bracketed paste,
  synchronized output, and the kitty keyboard protocol. `TERM` defaults to
  `xterm-256color`.
- Mouse reporting (X10, normal, button, any) with SGR, urxvt, UTF-8, and pixel
  protocols. Bracketed paste and focus event modes.
- Scrollback viewport with a slim position indicator, mouse selection with
  primary and clipboard copy, double-click word selection, triple-click line
  selection, drag auto-scroll, incremental search with highlighted matches,
  URL detection with Ctrl+click, and a confirmation prompt before closing
  when enabled.
- Blinking cursor driven by a timer, faint text dimming, synchronized output
  frame holding, and display-refresh frame pacing with dirty tracking. The
  top-level `fps` setting caps the rate; buffer swaps stay non-blocking so
  input and PTY reads are never stalled.
- Alternate-screen wheel scrolling with mode 1007 (wheel events become arrow
  keys) and non-blocking buffer swaps so hidden windows cannot stall the
  event loop.
- Lua configuration with hot reload, diagnostics overlay, and callback key
  bindings (`src/lua`).
- Optional session daemon `doggyd` that keeps PTY sessions alive across
  window detach and reattach and restores the exact grid, colors, and
  scrollback (`src/daemon`).

## Repository layout

- `assets/`: logo used in this README and installed as the desktop icon
  (`logo.png`, plus a 256x256 copy for the icon theme).
- `docs/`: man pages for `doggy` and `doggyd`.
- `Makefile`, `install.sh`, `doggy.desktop`: build, install, and desktop
  integration files.
- `main.odin`, `input.odin`, `actions.odin`, `daemon_client.odin`: frontend
  entry point, key and mouse handling, actions, search and selection, and
  daemon client.
- `src/pty/`: PTY allocation, child lifecycle, non-blocking reads, resize.
- `src/vt/`: VT500 state machine parser, terminal dispatchers, snapshot.
- `src/grid/`: cell grid, scroll regions, scrollback ring, search.
- `src/render/`: font, atlas, renderer.
- `src/window/`: shared window types and dispatch, X11/GLX backend with
  XIM, and native Wayland/EGL backend with xkbcommon, clipboard, and IME.
- `src/config/`: typed configuration with compiled defaults and key combos.
- `src/lua/`: embedded Lua 5.4 config loader and hooks.
- `src/daemon/`: Unix socket protocol and session daemon loop.
- `doggyd/`: daemon entry point.
- `shaders/`: cell vertex and fragment shaders.
- `tests/`: headless unit tests.

## Build

Requirements on Linux: Odin (`dev-2026-12`), C library headers, libutil,
FreeType, HarfBuzz, fontconfig, X11, GLX/OpenGL, EGL, `libwayland-client`,
`libwayland-egl`, `libwayland-cursor`, `libxkbcommon`, and Lua 5.4 (through
`vendor:lua`).

```sh
mkdir -p bin
odin build . -out:bin/doggy
odin build doggyd -out:bin/doggyd
```

The output path must not be the `doggyd` source directory. Keep both
binaries in the same directory so the client can find `doggyd` on demand.

## Installation

```sh
./install.sh                      # build and install to /usr/local
./install.sh --prefix="$HOME/.local"
./install.sh --uninstall
```

The script builds both binaries and installs `doggy` and `doggyd` to
`$PREFIX/bin`, the shaders to `$PREFIX/share/doggy/shaders`, the desktop entry
to `$PREFIX/share/applications`, the icon to `$PREFIX/share/pixmaps` and
`$PREFIX/share/icons/hicolor/256x256/apps`, and the man pages to
`$PREFIX/share/man/man1`. It uses `sudo` when the prefix is not
writable. `make`, `make test`, `make clean`, `sudo make install`, and
`sudo make uninstall` are available directly and honor `PREFIX` and `DESTDIR`.
The installed `doggy` finds its shaders relative to its own binary
(`../share/doggy/shaders`); set `DOGGY_SHADERS` to override that directory.

## Run

```sh
./bin/doggy
./bin/doggy --help
./bin/doggy --config /path/to/init.lua
./bin/doggy --new-session      # daemon mode: always create a new session
DOGGY_BACKEND=x11 ./bin/doggy  # force X11 / XWayland
DOGGY_BACKEND=wayland ./bin/doggy
```

Without `DOGGY_BACKEND`, Doggy tries the native Wayland backend and falls back
to X11 when no Wayland compositor is reachable. `DOGGY_BACKEND=wayland` fails
instead of falling back; `DOGGY_BACKEND=x11` skips Wayland entirely.

The config path is chosen in this order: `DOGGY_CONFIG`, `--config`,
`$XDG_CONFIG_HOME/doggy/init.lua`, `$HOME/.config/doggy/init.lua`.

Run the daemon manually with:

```sh
./bin/doggyd --socket /run/user/$UID/doggy.sock --foreground
```

Without `--foreground` or `--no-daemonize`, `doggyd` forks into its own
session. The socket is created with mode `0600`, and a stale socket file is
replaced only when no daemon answers on it.

## Configuration

Doggy reads `~/.config/doggy/init.lua`. When the file or a key is missing,
font and colors first come from the desktop: the fixed-width font in KDE's
`kdeglobals` (`[General] fixed`) and the terminal palette Quickshell generates
from the Material You wallpaper theme (`material_colors.scss` in the
Quickshell state directory). If those files are missing, compiled defaults are
used. The desktop files are read at startup and on each config reload. Syntax
errors fall back to defaults and show a diagnostic overlay and a stderr line. Field type errors and out-of-range
  values are clamped and reported without stopping the terminal. The file is
  checked once per second; a change reloads colors, scrollback capacity, font
  metrics, opacity, and key bindings while sessions keep running. Each reload
  evaluates the file with fresh config tables, so a removed section returns to
  its compiled default; old Lua key callbacks are released from the registry.

### `font`

| Field | Default | Meaning |
| --- | --- | --- |
| `family` | `"monospace"` or desktop fixed font | Regular font family |
| `size` | `13` or desktop fixed font size | Pixel size, clamped to 4..96; KDE point sizes convert at 96 DPI |
| `bold_family` | `""` | Optional bold family |
| `italic_family` | `""` | Optional italic family |
| `ligatures` | `true` | Enable ligature shaping |
| `cell_width_scale` | `1.0` | Cell width multiplier |
| `cell_height_scale` | `1.0` | Cell height multiplier |

### `window`

| Field | Default | Meaning |
| --- | --- | --- |
| `padding` | `8` | Inner padding in pixels, clamped to 0..64 |
| `opacity` | `1.0` | Window opacity, clamped to 0..1; rendered as premultiplied buffer alpha on Wayland and set through `_NET_WM_WINDOW_OPACITY` on X11 |
| `decorations` | `true` | Request window manager or compositor decorations; applied through `_MOTIF_WM_HINTS` on X11 and `zxdg_decoration_manager_v1` on Wayland, and updated on config reload |
| `confirm_close` | `false` | Ask before closing the window |
| `dynamic_title` | `true` | Follow the terminal title escape sequences |

### `colors`

`foreground`, `background`, `cursor`, `selection_fg`, and `selection_bg` take
`"#rgb"` or `"#rrggbb"` strings. `palette` is a table of 16 colors; both
`palette[0..15]` and one-based arrays are accepted.

Compiled defaults: foreground `#d4d4d4`, background `#1e1e1e`, cursor
`#ffffff`, selection foreground `#ffffff`, selection background `#264f78`, and
a standard 16-color ANSI palette. With a Quickshell Material You theme,
`term0`..`term15` supply the palette, `term0` and `term7` the background and
foreground, and `onSecondaryContainer` and `secondaryContainer` the selection.

### `fps`

Top-level `fps` caps presentation. `0` (the default) uses the display refresh
rate reported by the Wayland output, with 60 as fallback. Values are clamped
to 0..1000.

### `scrollback`

| Field | Default | Meaning |
| --- | --- | --- |
| `lines` | `10000` | History ring capacity, clamped to 0..2000000 |
| `multiplier` | `3.0` | Wheel scroll speed multiplier |

### `keys`

A `keys` table replaces the default bindings. Keys are combos such as
`"ctrl+shift+c"` or `"ctrl+alt+k"`. Values are action names or Lua functions.
Combos are normalized: modifier order is `ctrl`, `alt`, `shift`, `super`,
names are lowercase, `plus` maps to `equal`, and `page_up` maps to `pageup`.

Actions: `copy`, `paste`, `search_open`, `font_size_delta`,
`spawn_window`, `detach_session`, `toggle_fullscreen`, `toggle_maximize`,
`minimize`. The window control actions use xdg_toplevel requests on Wayland and
EWMH messages on X11.

Default bindings:

| Combo | Action |
| --- | --- |
| `ctrl+shift+c` | copy |
| `ctrl+insert` | copy |
| `ctrl+shift+v` | paste |
| `shift+insert` | paste |
| `ctrl+f` | search_open |
| `ctrl+equal`, `ctrl+shift+equal` | font_size_delta (larger) |
| `ctrl+minus` | font_size_delta (smaller) |
| `ctrl+0` | font_size_delta (reset) |
| `ctrl+shift+n` | spawn_window |
| `ctrl+shift+d` | detach_session |
| `f11` | toggle_fullscreen |

Example:

```lua
keys = {
    ["ctrl+shift+c"] = "copy",
    ["ctrl+shift+v"] = "paste",
    ["ctrl+f"] = "search_open",
    ["ctrl+shift+d"] = "detach_session",
    ["ctrl+alt+k"] = function()
        doggy.write("echo hello\n")
    end,
}
```

### `daemon`

| Field | Default | Meaning |
| --- | --- | --- |
| `enabled` | `false` | Route the window through `doggyd` |
| `socket_path` | `/run/user/$UID/doggy.sock` | Absolute path under 108 bytes, no `..` |

### Lua helpers

- `doggy.write(text)` sends bytes to the terminal session input.
- `doggy.log(text)` shows a diagnostic overlay line and writes stderr.
- `doggy.on(event, fn)` registers a handler for `startup`, `bell`, or
  `config_reload`.

## Keyboard and mouse

Text input is UTF-8. Arrow, Home, End, Insert, Delete, Page Up, Page Down,
and F1..F12 honor application cursor mode and xterm modifier parameters.
Kitty keyboard flags 1 and 8 switch modified or all printable keys to CSI u
encoding, flag 2 reports press, repeat, and release event types, flag 4 adds
shifted and base layout alternate keys, and flag 16 embeds associated text as
Unicode code points. Functional keys carry event types when flag 2 is active.
Repeated keys are detected on both X11 and Wayland.

Shift+Page Up and Shift+Page Down scroll the viewport. The mouse wheel scrolls
by `3 * scrollback.multiplier` lines unless the child enabled mouse reporting
or Shift is held. On the alternate screen with mode 1007 enabled, the wheel
sends arrow keys instead. While history is active, a thin scrollbar thumb is
drawn on the right edge.

Ctrl+Shift+C or Ctrl+Insert copies selection text to CLIPBOARD. On both
backends, mouse selection also copies to PRIMARY on release, and middle click
pastes PRIMARY. Ctrl+Shift+V or Shift+Insert pastes CLIPBOARD. Double-click
selects a word and triple click selects the row. Dragging beyond the top or
bottom edge scrolls the viewport. Ctrl+click opens an `http://` or `https://`
URL with `xdg-open`.
New output arriving while the viewport is scrolled keeps the same history
lines in view instead of jumping. A selection stays on its text when old
history lines are evicted, and copied soft wrapped rows join without a newline.

Ctrl+F opens the search overlay. Typing updates matches immediately, Enter
and Up/Down move between matches, Escape closes the search and clears marks.

Input method composition is supported on both backends. The Wayland backend
uses `zwp_text_input_manager_v3` / `zwp_text_input_v3`: it enables the input
method on keyboard focus, reports the text cursor rectangle on every redraw,
shows preedit text inline at the cursor, and sends committed UTF-8 text to the
shell or the search overlay. The X11 backend opens an XIM input context with
`XIMPreeditCallbacks | XIMStatusNothing`, converts XIM preedit draw callbacks
to inline preedit events, and reads committed UTF-8 text through
`Xutf8LookupString`, falling back to an input method with its own preedit
window or plain `XLookupString` when callbacks are unavailable.

## Session daemon

When `daemon.enabled = true`, Doggy connects to `doggyd` and asks to attach a
detached session or create a new one. If the socket is missing, Doggy starts
the `doggyd` binary from its own directory, or the path in `DOGGY_DAEMON` when
that variable is set.

`Ctrl+Shift+D` sends the exact terminal snapshot to the daemon and closes the
window without sending SIGHUP to the child. The daemon keeps reading the PTY,
parses output, answers terminal queries, and updates its mirror terminal. Run
`doggy` again to attach the most recent detached session. `Ctrl+Shift+N`
opens a new window with a new session.

Protocol: Unix stream socket, frames are one kind byte and a little endian
32-bit payload length followed by the payload. Message kinds are `HELLO`,
`SNAPSHOT`, `OUTPUT`, `INPUT`, `RESIZE`, `DETACH`, `DETACHED`, `CHILD_EXIT`,
`ERROR`, and `CLIPBOARD`. OSC 52 writes parsed while a session is detached
are buffered and sent as a `CLIPBOARD` frame after the snapshot when a window
attaches, so the new window takes clipboard ownership with the latest text. Snapshots use magic `DGS1`, version 1, and include grid
dimensions, primary and alternate cells, scrollback, palette and color
overrides, cursor and saved cursor, modes, charsets, mouse and kitty state,
and pending parser buffers. This keeps reattach exact even in the middle of
an escape sequence.

## Tests

```sh
odin test tests
odin test .
```

Run `make test` to run both suites. The suite is headless and covers the VT parser state machine, every
implemented escape sequence, grid operations and scrollback, PTY spawning and
resize, fonts and shaping, configuration defaults and normalization, Lua
loading, reload reset, and diagnostics, snapshot save and restore, daemon
protocol codecs, key encoding for legacy and kitty keyboard flags, and window
backend preference and dispatch guards.

Interactive checks in Wayland Doggy exercised Vim 9.1 editing and saving,
htop 3.4.1 display and quit, and tmux 3.5a session attach, pane splits, and
shell commands in each pane.

## Known limitations

- On X11, transparency requires a compositing manager that honors
  `_NET_WM_WINDOW_OPACITY`.
- Glyph fallback uses fontconfig to load installed faces for missing scripts;
  code points that no installed font covers still render as replacement boxes.
- Wayland tiled windows remain sized by the compositor; resize requests are
  honored when the window is floating.
- Wayland decoration mode and maximize/minimize requests follow compositor
  policy; for example, Hyprland 0.57 keeps server-side decorations and ignores
  maximize and minimize requests for tiled windows.
