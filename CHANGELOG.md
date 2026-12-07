# Changelog

All notable changes to this project will be documented in this file.

## [Unreleased]

### Flowcharts

- Flowcharts show stroke colours now. Nodes take them from `classDef`,
  `A:::name`, `class A,B name` and `style A stroke:#hex`. Edges take them from
  `linkStyle N` and `linkStyle default`.
- `classDef default` colours every node unless the node's own class sets a
  stroke.
- A line that edges of different colours share stays uncoloured.
- mercat reads only `stroke`, as `#rgb` or `#rrggbb`. It ignores fills, text
  colour and subgraph colours.
- Colour follows `--color` and `NO_COLOR`. `--format plain` output is the same.
- A `.mmd` file or piped diagram draws in the body text colour. Diagrams in
  markdown keep the code colour.
- An edge written twice (`A --> B` twice) draws as two straight parallel
  lines. Before, both copies looped round the side and crossed (#143).
- A straight edge with a head at each end (`A <--> B`, `o--o`, `x--x`) now
  shows a line between its heads, so a dotted or thick edge shows its kind.
- Groups of nodes that no edge joins no longer share rows. Each group is laid
  out by itself, and the groups stand side by side in the order the source
  names them, with the usual gap between them. Their first boxes line up. A
  row that would pass the width wraps, and inside a subgraph it wraps to fit
  the subgraph. A loop back stays beside its own group. This holds in class
  diagrams too, notes included. A subgraph whose groups have an edge to its
  border is laid out as before, and in a narrow terminal its unrelated nodes
  are still packed side by side.

### Class diagrams

- Class diagrams are drawn by the flowchart layout now, so they fit the width,
  route around boxes and switch direction when needed. Before, classes stood
  three to a row and wide diagrams were not drawn.
- A class box shows its stereotypes (`«interface»`), its name, then its
  attributes and its operations, with a `├──┤` line between compartments.
  A class with no features is its name alone. A class with any feature shows
  both compartments; an empty one is a blank row, so operations never pass
  for attributes.
- Feature lines keep their text as written (`+`, `-`, `#`, `~`, `$`, `*`) and
  are never wrapped; too wide clips with `»`. Long class names break at their
  spaces.
- `Box~T~` shows as `Box<T>`, also inside features. Backticked names and
  `class A["label"]` work.
- Each relation is drawn solid or dashed, with its own end mark:
  `△` for inheritance and realization, `◆` composition, `◇` aggregation,
  an arrowhead for association and dependency, `○` lollipop. Two-way forms such as
  `<|--|>` and `*--*` mark both ends. Relation labels are drawn.
- Relations of one kind at one class share one tree: three subclasses meet
  their parent under a single `△`, parts under a single `◆` or `◇`, and
  plain associations and links join the same way; each kind at a class gets
  a tree of its own. Every mark on a tree keeps one plain line cell before
  the tree turns or branches. Two classes related to each other never hang
  on one tree, a tree never leaves its namespace, and a tree that would cross
  another tree, or itself, or that would close a loop of ink, is drawn as
  separate lines; so is every tree when sharing would turn the diagram's
  direction. A relation with a label or a multiplicity, a dependency (`..>`),
  a dashed link (`..`), a lollipop, a two-way form such as `<|--|>` and a
  note's line always keep a line of their own, and different kinds never share.
- The parent or the whole is drawn first: above in `TD`, or to the left
  when the diagram is turned sideways to fit its labels. `direction` is
  followed.
- When the width is short, a class diagram gives way in a fixed order:
  tighter gaps, then names broken at their spaces, then top-down and
  left-right swap, then no padding inside boxes, and only then a clip. Each
  step keeps the ones before it, and the declared direction stays whenever it
  fits.
- A relation never crosses another relation right next to its triangle,
  diamond or arrowhead, and never runs along another class's border. When a
  direction can only be drawn that way, the diagram turns; when a relation
  has no clean path at all, it is left out with a warning. A relation is
  never left out to make room: a class's loop to itself that the width
  would cut is drawn and clipped, with a warning.
- Notes are drawn as rounded boxes. `note for X "text"` hangs off its
  class on a dashed line with no head; `note "text"` stands alone. `\n` or
  `<br>` breaks a note's line, and a long note breaks at more of its spaces
  before the drawing is clipped. A note for a name that is no class stands
  alone, with a warning. A note line without its quoted text, or with more
  after it, is reported and not drawn.
- A `namespace` is drawn as a titled frame around its classes, notes and
  inner namespaces. A relation that crosses a frame keeps a line and a port
  of its own in every direction: it goes round the classes in its way,
  passes the frame clear of its title and corners, meets other lines only
  by crossing them straight, and may leave or reach its class on any side.
  A class grows to give each such relation its port, so a fan of relations
  into a namespace can stay in the declared direction, and their labels get
  room. A namespace with neither a class nor a note in it is not drawn,
  with a warning. Only when some relation still finds no such path across
  a frame is no frame drawn, with a warning.
- A class diagram drawn in a direction other than its declared one says so
  with a warning.
- Multiplicities (`Customer "1" --> "*" Order`) are drawn at their own end of
  their own relation, past its mark: right of the line where it runs up and
  down, below it where it runs across. The layout leaves room for them, also
  where several lines leave or meet one class and beside a namespace frame.
  A drawing that leaves a multiplicity out is never chosen over one that
  draws them all, even when that one turns the declared direction. When the
  width is short, a left-right drawing first moves the widest multiplicities
  under their lines' last cells, a few at a time, wherever they fit there;
  then relation labels give up their room. A top-down drawing keeps the rows
  its multiplicities need, and only relation labels give theirs up. A
  multiplicity is drawn clear of other relations' lines and marks and never
  passes its relation's own label; where it cannot be,
  it is still drawn and the touch is reported. Where a line running across
  is too short for it, it stands under the line's last cell and runs along
  the class's bottom outline. A relation from a class to itself draws both
  its multiplicities. For now its loop grows as far as they need, but never
  round another class; where a class stands in the way, the loop keeps its
  usual shape and the multiplicities take the room left, with a warning.
  One with no clear place is drawn on the blank cells nearest its line's
  end, with a warning, and never over another line, mark, class or label;
  where it touches another label, that is reported too.
  Where no such cells are left, or its relation crosses a namespace frame,
  it may still be left out with a warning, placed as before. Multiplicities
  are written before relation labels, so a relation's label keeps out of
  their cells and out of every place where it would read as a multiplicity
  at any relation's end, written or not; where its line has no other place,
  that label is left out with a warning.
- Not drawn yet, with a warning: styling (`classDef`, `style`, `cssClass`,
  `:::`).
- A class diagram with no classes shows its source, with a warning.

## [0.3.8]

### Flowcharts

- Fan-out edges no longer go missing next to a mixed fan-in.
- Back edges can now loop over the top, so fewer of them cross.
- A back edge no longer stops forward edges sharing a line.
- LR and RL columns are tighter.
- Layouts with fewer crossings win more often.
- Back edges from one box share one line.
- A back edge in and a back edge out of one box stay apart.
- Self-loops keep away from back edges.
- No line crosses right behind an arrowhead.

### Claude Code mod

- A warning no longer hides a drawn diagram. The raw block stays only when
  mercat fails to draw it.
- A warning about the diagram shows above it, including a line mercat could not
  draw. A problem in your config no longer turns diagrams back into code.

## [0.3.7]

### Install

- **0.3.6 packages.** The 0.3.6 release shipped without the Linux ARM
  download, the `.deb`/`.rpm` packages and the Homebrew update. This release
  ships all of them, with the same changes as 0.3.6.

## [0.3.6]

### Sequence diagrams

- **Activations follow the source order.** A bar now starts on the line of
  the message before its `activate`, not on that message's label row. After
  a self-message it starts under the return arrow; before any message, one
  lifeline row under the boxes. After a note it starts under the note, inside
  the note's fragment operand. When a note comes next, the bar starts one row lower so the
  note opens inside it. An `activate` placed after another `deactivate`
  starts on that bar's bottom row. When the message line runs past the
  participant without touching it, the bar starts under the line.
- **Empty activations still draw.** An `activate` followed straight by its
  `deactivate` draws a two-row bar instead of an open top.
- **Nested activations step right.** A nested bar sits one column right of
  its parent and covers the parent's right side (`│┌─┐`), also when it
  reopens. It starts under the message line and its parent ends one row
  below it. Two bars opened and closed back to back share their corners
  (`┌┌─┐`).
- **Notes cover activations.** A note over participants is drawn on top of
  their bars. Its side sits on a busy lifeline (one column further right per
  nested bar), or one column past a bare one, so notes are a little narrower. A note over one busy participant now stays
  over it instead of moving to its right.

## [0.3.5]

### Sequence diagrams

- **Blocks are drawn.** `loop`, `alt`, `opt`, `par`, `critical` and `break`
  used to be dropped, so both branches of an `alt` read as always happening.
  Each block is now a box around just the participants it involves, with its
  kind and guard on the top edge; `else`, `and` and `option` are dashed
  dividers. Nested blocks sit one cell inside.
- **Activations follow the source.** Bars start and end where `activate`,
  `deactivate` or `+`/`-` put them, including after a block's `end`. A bar
  reopened right after closing joins at `├─┤`; a message passing a bar shows
  `│┄│`.
- **Labels sit above their line**, inside one gap, never on a bar. Gaps are
  only as wide as their labels plus a 3-column margin.
- **Lost and async messages.** `-x` ends in `×` and `-)` ends in `>`, distinct
  from `►`.
- **Participant names are never shortened**; long ones wrap inside their box.
- **Narrow widths.** When a diagram is too wide, the margin shrinks, then the
  widest label breaks at a word, then a plain diagram (no activations, blocks
  or notes) may draw left-right; if nothing fits, the source is shown with the
  reason.

Flowchart, class, ER and state output is unchanged.

### Claude Code mod

- **Dropped labels no longer hide the diagram.** When mercat drops an edge
  label it has no room for, the diagram is drawn with a warning line above it,
  like the clip warning. A dropped edge still keeps the raw block.
- **Install hint.** When mercat is missing, the mod links to the README's
  install section instead of naming Homebrew.

### Install

- **Nix.** mercat is packaged in `numtide/llm-agents.nix`; see the README.

## [0.3.4]

### Claude Code mod

- **`/mercat off` and `/mercat on`.** Off shows mermaid blocks in replies as
  written; on draws them again. Each new session starts on.
- **No regex stall on long output.** Trailing whitespace is trimmed without a
  backtracking regex.

### Hardening

- **Deeply nested documents no longer crash.** Lists, quotes and emphasis
  nested hundreds or thousands of levels deep render instead of overflowing a
  counter or the stack. Emphasis nested past 64 levels keeps its text, unstyled.
- **Huge footnote numbers.** A footnote link like `#fn:18446744073709551615`
  no longer makes the TUI allocate an index that large.
- **Config is never read from the working directory.** With `HOME` and
  `XDG_CONFIG_HOME` both unset, mercat used to read
  `./.config/mercat/config.toml`; a config names programs to run, so it now
  reads none. `--help` shows `Config: none`.
- **Symlinks in shared directories.** When resolving an output path, a symlink
  in a sticky world-writable directory such as `/tmp` is only followed if it
  belongs to you or to the directory's owner.
- **TUI selection highlight** stops at the window edge.

## [0.3.3]

### Claude Code mod

- **mercat for Claude Code.** A new mod in `mods/mercat` draws mermaid fences
  in Claude's replies with mercat, warns above a clipped diagram, and adds
  `/mercat [file]` to open a rendered side pane. Install with
  `/plugin marketplace add tawago/mercat` then `/plugin install mercat@mercat`.

### Build

- **Zig 0.17.0.** Zig 0.15.1 cannot link against the macOS 27 SDK; mercat now
  builds with Zig 0.17.0. Rendered output is unchanged.

## [0.3.2]

### Markdown

- **Blocks inside list items render.** Code blocks, quotes, tables, extra
  paragraphs and HTML inside a list or task item now render in order, indented
  under the item's text. A fenced block under `1. Install:` used to fail with
  `error: DisallowedControl` and print nothing.
- **HTML blocks.** Comments are hidden; `<p>`, `<div>`, `<details>` and
  `<center>` wrappers are dropped but their text is kept; `<summary>X</summary>`
  shows as `▸ X`; `<br>` breaks the line; `<img>` and `<a href>` render like
  markdown images and links. Multi-line HTML blocks no longer crash.
- **One bad block no longer fails the document.** A block that cannot be
  rendered (an unexpected internal error) is shown as dimmed raw source, cleaned
  like all other text (bad bytes and controls become `�`, invisible format
  characters are dropped), and mercat prints one warning and exits 0. The text
  is never replaced by a placeholder. Previously
  the whole run failed with `error: InvalidUtf8` or `error: DisallowedControl`.
- **Invalid UTF-8 is decoded, not fatal.** Input is decoded before parsing:
  each invalid sequence becomes `�` (U+FFFD, one per maximal subpart), so the
  document renders as normal markdown (headings stay headings, table rows stay
  in their table), with one warning such as
  `mercat: warning: notes.md: invalid UTF-8 at line 3, column 7 (2 bytes
  replaced with U+FFFD)`. The `pcre_exec: -10` noise is gone. Files that start
  with a UTF-16 byte order mark are transcoded to UTF-8.
- **Invisible and control characters no longer hide text.** A soft hyphen,
  zero-width space, bidi control or other invisible format character is
  dropped; C0/C1 controls such as BEL and ESC are shown as `�`. Before, a
  paragraph containing one rendered as `[block could not be rendered]`.
  Escape sequences in text, code, link URLs, tables, front matter or character
  references (`&#27;`) never reach the terminal.
- **Inline HTML across lines.** A paragraph with a tag or comment that spans
  lines (`<span\nclass=x>`, `<!-- a\nb -->`, `<a\nhref="u">`) renders
  normally instead of falling back to raw source: the tag is shown on one line,
  inline comments are hidden, and an inline `<br>` breaks the line.
- Links with an empty URL (`[text]()`, `<a href="">text</a>`) no longer show a
  stray `<>`; an empty `<a href=""></a>` shows nothing.
- Block quotes have one space after the bar in every theme (was three before
  plain text), and the extra blank line after each quote is gone.

### CLI

- **Clear errors and exit codes.** Every message on stderr reads
  `mercat: error|warning|note: …`, with file names and plain-language reasons
  instead of Zig error names. Unknown options suggest the closest match
  (`unknown option '--colr' (did you mean '--color'?)`), and invalid values list
  the valid ones. Exit status is 0 on success, 1 on a runtime or I/O failure,
  and 2 on a usage error (including running with no input on a terminal).
- **Broken pipes are quiet.** `mercat big.md | head -1` exits 0 with no error.
- **Argument syntax.** `--opt=value`, `-w80`, bundled short flags (`-pw 40`) and
  `--` all work.
- **`--theme`** is the main name for theme selection; `--style` remains as an
  alias. **`--list-themes`** prints built-in and user themes, one per line.
- **`--color auto|always|never`** and `[display] color`. Piped output has no
  escape codes by default; `NO_COLOR`, `CLICOLOR_FORCE`, `FORCE_COLOR` and
  `TERM=dumb` are honored. `--color=always`, `CLICOLOR_FORCE` and
  `FORCE_COLOR` force color on stdout only: diagnostics follow stderr's own
  terminal, `NO_COLOR` and `TERM` state, and `--color=never` or
  `[display] color = "never"` applies to usage errors too.
- **A bad config never stops a run.** Unknown keys and sections and invalid
  values are reported as `config.toml:LINE: …` warnings with a suggestion, and
  the default is kept. Invalid `MERCAT_*` environment values warn the same way.
- `--width` accepts 0 (auto) or 20..1000.
- `-t` checks its input before reading stdin: a piped stdin or stdout, or a
  directory, is a usage error instead of a hang, and the message names the
  cause (`stdin is a pipe; run without the pipe or drop -t`). Bare `-t` opens
  `./README.md`.
- Empty input produces empty output. A pager that cannot start is reported
  once and the output is written directly; a pager that exits non-zero no
  longer causes the document to be printed twice.
- `--help` gains Environment and Exit status sections and shows the config
  file path.
- Did-you-mean prefers a unique prefix (`--out` suggests `--output`), and a
  single-dash long option (`-width 80`) is reported as such with a
  `did you mean '--width'?` note instead of a misleading `-w` error. Unknown
  themes suggest the closest name (`drakula` → `dracula`); every enum error
  reads `expected one of: …`.
- Output write failures read `cannot write to stdout: …` or
  `cannot write '<path>': …`; a closed stdout is `bad file descriptor`. An
  empty `-o` value and `--monochrome` without `--format png` are usage errors.
- **`-o` writes through symlinks.** `--format png` and `--format plain` with
  `-o` write to a symlink's target (a dangling link creates it) instead of
  replacing the link, replace a regular file atomically from its own directory
  (keeping its permissions), and write into an existing fifo, device or socket
  directly instead of replacing it with a file.
- A file name with a component longer than 255 bytes is reported as
  `<path>: file name too long` (exit 1) instead of crashing.
- Config lines mercat cannot parse (`[section` without `]`, no `=`, an
  unterminated string) warn `path:N: cannot parse line` and no longer shift
  later keys into the previous section; string keys given a non-string value
  (`pager = 5`) warn and are ignored.

### TUI

- **Key bindings follow less and vim.** `Ctrl-E` / `Ctrl-N` and `Ctrl-Y` /
  `Ctrl-P` move a line; `f` / `Ctrl-F` page down and `b` page up; `d` / `u`
  and `Ctrl-D` / `Ctrl-U` move half a page; `<` / `>` jump to the top and
  bottom; `F1` opens help. One key table drives key handling, the help overlay
  and the README table, so they cannot drift apart.
- **Changed keys.** The subgraph-edge toggle moved from `b` to `B` (`b` now
  pages up, as in less). `f` pages down; `Enter` still follows footnote links.
  The `l` layout key is gone: it changed nothing on screen (#83). `h` no
  longer opens help.
- **Home / End work in tmux, GNU screen and the Linux console**, which send
  `ESC [1~` / `ESC [4~`; these keys were ignored before.
- **Help overlay.** A bordered card titled `mercat <version> — keys`, grouped
  into Move, Search, File, View and Other, drawn over the dimmed document. It
  fits at 80x24 in two columns; on smaller screens it scrolls with
  `j`/`k`/`PgUp`/`PgDn` and shows `↓ more`. `Esc`, `q`, `?` or `F1` closes it.
  Before, it silently cut off its last entries on a 24-row terminal.
- **Status line.** It spans the full width: the file name and any message on
  the left, the position on the right (`L 30-58/897 6%`, or `Top` / `Bot` /
  `All`). Messages, `Copied "…"` and a failed reload disappear after 2
  seconds; warnings (invalid UTF-8 at startup or after a reload, copy failures)
  after 5 seconds. None hides the position. Text is clipped by display width at character boundaries, so
  wide (CJK) names no longer misalign the bar. A long search query shows its
  end (`…tail`) with the cursor right after it.
- **Search.** `/` opens an incremental, smart-case search prompt in the status
  line (`Enter` confirms, `Esc` or `Ctrl-C` cancels); `n` / `N` step through
  matches with wraparound. All matches are highlighted and the current one
  uses the theme accent; the status line shows `[3/17] /mermaid` or
  `Pattern not found: foo`. Matches are recomputed on resize and reload.
  `Esc` clears the selection first, then the search highlights; an empty
  search (`/` then `Enter`) clears them too. `Ctrl-C` in the prompt cancels
  instead of quitting, and `Ctrl-Z` cancels the prompt and suspends.
- **Honest copy messages.** `Copied "…"` appears only when the clipboard tool
  or OSC 52 delivered the text; otherwise the status line says
  `Copy failed: …` with the fix (selection too large for OSC 52, no
  `wl-copy` / `xclip` / `xsel`, or `tmux set -s set-clipboard on`). Under tmux
  mercat sends plain OSC 52 instead of a passthrough wrapper that tmux drops
  by default; GNU screen gets a screen-style passthrough (the old wrapper was
  tmux-only).
- **Editor resolution.** `e` uses `[general] editor` when set, else `$VISUAL`,
  `$EDITOR`, or the first of nvim/vim/vi/nano on `PATH`. Editor commands may
  carry arguments (`code --wait`). The default config no longer hard-codes
  `vim`.
- **No more crashes on edit/reload failures.** A missing editor or a deleted
  file used to exit with `error: FileNotFound`; the TUI now keeps the current
  document and says what went wrong in the status line.
- **Terminal restore.** SIGTERM, SIGHUP, SIGINT and SIGQUIT, panics and fatal
  signals (SIGSEGV/SIGBUS/SIGILL/SIGFPE) restore the terminal (alt screen,
  mouse, cursor, tty mode) before exiting; crashes print where to report them.
  `Ctrl-Z` (and `kill -TSTP`) suspends cleanly and redraws on `fg`.
- **Suspended mercat can be killed.** `kill %1` (or `kill -HUP %1`) on a
  suspended mercat ends it instead of leaving it `Stopped (tty output)`, and
  `bg` stops it again (`Stopped (tty input)`) without touching the terminal
  until `fg`.
- **Resize while suspended.** Returning with `fg`, or from the editor, re-reads
  the terminal size, so a window resized meanwhile is redrawn at its new size
  instead of the old width.

### Diagrams

- **Flowchart edge labels no longer go missing (#10).** Each labeled edge gets
  its own run, and the label sits on it. A labeled edge into or out of a
  subgraph draws its label inside the frame. Diagrams with labeled edges grow
  by a few rows (top-down) or columns (left-right).
- **Labels never lie.** A label is never drawn where a reader would give it to
  another edge. When no honest place exists, mercat leaves the label out and
  prints one warning naming the edge, e.g.
  `mermaid: label "back again" on edge 3 (D -> B) has no faithful place and is
  not drawn`.
- The open Mermaid issues (#57-#85, tracked in #86) each carry a minimal
  reproduction in the GitHub issue itself.

### Known issues

- The TUI can hang on quit (`q`, `Ctrl-C`) or when starting the editor (`e`)
  if the terminal never answers the startup device-status query (#87). The
  reproduction script is in the issue.

### Development

- The test suite is trimmed: duplicate and restated tests are merged into
  tables or removed, and the long fuzz runs moved to the opt-in
  `zig build test-fuzz-long` step. `zig build test` runs much faster.
- `tests/repro` is removed. Reproductions live in their GitHub issues, and a
  fixed issue gets a regression test next to the code.

## [0.3.1]

### Diagrams

- **One fit ladder.** Sequence, class, ER and state diagrams now share one
  in-order fit ladder. When a diagram does not fit the width, mercat prints
  `warning: mermaid: <kind> diagram not drawn: width N > budget M` on stderr
  instead of silently showing the source.
- **Sequence diagrams wrap long message labels** to fit narrower terminals.
  Lines break only at spaces or between CJK characters, never inside a word; a
  diagram that needed 102 columns now draws at 61.
- Wrapped sequence text draws accents, combining marks, flags and emoji
  (including ZWJ sequences) whole.

## [0.3.0]

### Flowcharts

- **New flowchart renderer.** Fans share one rail instead of a tangle of parallel
  strokes, edges that cross subgraph borders route around existing ink, and
  arrowheads always sit on a straight run into their node.
- **Edge labels stay on their own edge** and keep clear of other edges' ink.
- **Shorter diagrams.** Gaps between ranks hold only the rows their ink needs,
  so tall empty gaps are gone.
- Emoji, CJK, combining marks and other wide or zero-width characters in labels
  are measured by display width, so boxes and rows no longer skew.

### Text and Unicode

- **Unicode 17.0.0** is now the width and grapheme authority for markdown,
  export, the TUI and diagrams.
- Malformed UTF-8 is rejected with `error: InvalidUtf8` instead of being passed
  through byte by byte.
- Documents containing invisible control characters (soft hyphen, zero-width
  space, LRM/RLM, word joiner) are rejected with `error: DisallowedControl`.
- Table cells collapse runs of spaces; links and images with multibyte URLs are
  measured in columns, so such tables come out narrower.
- Tabs in front matter expand to four-column stops in every style.
- Sequence, class, ER and state diagrams drop a label whose characters are not
  all single code points (emoji with variation selector, flags, ZWJ sequences,
  combining marks, tabs).

### CLI

- `mercat --version` prints the built version and returns at once; it no
  longer contacts GitHub.
- Input is capped at 256 MB.
- Mermaid warnings on stderr are prefixed `mermaid` (was `mermaid_v2`).

## [0.2.1]

### Themes

- **New theme system.** Colors and glyphs now resolve through a single slot-based
  theme engine. Seven built-in presets ship: `dark`, `light`, `ansi`, `dracula`,
  `tokyo-night`, `pink`, and `markview`.
- **`--style <name>`** selects any preset or user theme at the command line;
  `[display] theme` and `MERCAT_THEME` accept the same free-form names (default
  `"dark"`).
- **`--dump-theme <name>`** prints a resolved theme as editable TOML.
- **User theme files.** Drop `<name>.toml` in `~/.config/mercat/themes/`
  (or `$XDG_CONFIG_HOME/mercat/themes/`) and select it by filename. Themes may
  `extends = "<preset>"` and override only the slots they want.
- Any of the 40 slots is overridable inline via `[theme.<slot>]`; structural
  glyphs live under `[theme.glyphs]` (`quote_bar`, `bullets`, `hr_glyph`,
  `task_ticked`/`task_unticked`, `table_style`). Colors accept xterm-256 indices,
  ANSI-16 names, or `#rrggbb` truecolor values.

### Front matter

- **YAML front matter renders as metadata** instead of leaking into the document
  as fake headings and horizontal rules. The offset-0 fence is peeled off before
  markdown parsing and carried as a dedicated block.
- Display styles via `[display] frontmatter`, the `--frontmatter` flag, or
  `MERCAT_FRONTMATTER`: `panel` (default), `dim`, `compact`, `raw`, `hidden`.
- TUI: `m` toggles a top-right metadata overlay listing the front matter entries.

### Input

- **Implicit stdin.** With no file argument, mercat reads stdin whenever it is a
  pipe or redirect; `-` still works. An interactive terminal prints usage and
  exits 1.
- **Bare Mermaid sources.** `.mmd`/`.mermaid` files render as a single diagram,
  and piped input whose first meaningful line starts at column 0 with a diagram
  keyword is rendered as a diagram with no ```` ```mermaid ```` fence needed.

### Packaging

- Releases now attach `.deb` and `.rpm` packages alongside the tarballs.

### Fixed

- v2 lexer rejected tight inline edge labels such as `-.text.->`.

## [0.2.0]

- **Complete rewrite of the flowchart renderer** (`mermaid_v2`): new parse → semantic graph → sketch → raster → paint pipeline with width-budget candidate selection
- Project renamed from `mdv` to `mercat`; the installed binary is now `mercat`
- Config path moved to `~/.config/mercat/config.toml` (the old `~/.config/mdv/` location is no longer read)
- Environment variables renamed `MDV_*` → `MERCAT_*` (e.g. `MERCAT_THEME`, `MERCAT_WIDTH`, `MERCAT_SYNTAX_THEME`)

## [0.1.2]

- Automate Homebrew tap updates after successful tagged releases
- Improve README install ordering and add project badges

## [0.1.1]

- Fix CI and release workflows for published binaries
- Keep installer and release automation aligned with the public GitHub repository
- Support maintainer-only internal validation from a sibling checkout

## [0.1.0]

- Initial planned public release
- CLI markdown rendering with syntax highlighting
- TUI pager with vim-style navigation
- Theme selection, pager support, config loading, and stdin support
