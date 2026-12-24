# FixParser (macOS)

macOS port of **FixParser** for Nextpad++ (original Windows plugin, GPL-2.0).
Pretty-print and inspect FIX protocol logs.

- **Hover** a FIX line → compact field quickview calltip (delimiters
  auto-detected: SOH, `|`, `^A`, `\u0001` escape).
- **Double-click** a FIX line (Nextpad++ 1.1.5+) or run
  **Inspect FIX message at caret** (any version) → dockable inspector panel
  with a history list and a field tree (Header/Body/Trailer/Diagnostics),
  tag names, types and enum descriptions resolved from the bundled QuickFIX
  dictionaries (FIX.4.0 – FIX.5.0SP2 / FIXT.1.1, auto-selected per message).
- **Pretty-print FIX log** → reformat the whole buffer, one message per line,
  pipe-delimited, as a single undo action.

## Host versions

Fully functional on 1.1.3/1.1.4/1.1.5. The double-click gesture needs 1.1.5
(the notification is not forwarded by older hosts); the equivalent menu
command covers older versions.

## Port notes

- `src/core` is the upstream C++17 core unchanged, except `Dictionary.cpp`,
  which parses QuickFIX XML with the **system libxml2** instead of pugixml
  (nothing vendored). Validated by `ctest` against the real bundled
  dictionaries.
- The Win32 panel (ListBox + TreeView) is an `NSSplitView` with an
  `NSTableView` history over an `NSOutlineView` field tree; registered via
  `NPPM_DMM_REGISTERPANEL` with restore metadata and no dock-side hint
  (fleet standard). Plain AppKit controls follow light/dark automatically.
- Mouse dwell is a shared fleet resource: tighten-only (lower to 300 ms when
  the current value is higher, never raise/reset), re-applied per view on
  buffer activation. The calltip is cancelled only when this plugin showed it.
- Dictionaries ship in `dictionaries/` next to the dylib
  (QuickFIX Software License — see `THIRD_PARTY_NOTICES.md`).

## Build

```sh
cmake -B build -DCMAKE_BUILD_TYPE=Release
cmake --build build -j8
ctest --test-dir build    # core + libxml2 dictionary tests
cmake --install build     # → ~/Library/Application Support/Nextpad++/plugins/FixParser
```
