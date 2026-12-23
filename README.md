# Sticky Notes

A lightweight macOS sticky notes app that floats over every window, captures notes instantly via a global hotkey, and lets you tidy them up at your own pace.

Built with AppKit. Three dependencies: [`KeyboardShortcuts`](https://github.com/sindresorhus/KeyboardShortcuts) for the global hotkeys, [`swift-markdown`](https://github.com/apple/swift-markdown) for the live-preview parser and [`Sparkle`](https://sparkle-project.org) for updates.

## Features

- **Global hotkeys**
  - `⌘⇧S` — new note (cursor focused, ready to type)
  - `⌘⇧F` — find a note (quick switcher)
  - `⌘⇧L` — open the Notes panel (active + archived)
  - `⌘⇧H` — hide/show all notes
- **Quick switcher** — `⌘⇧F` opens a Spotlight-style palette that searches titles, labels, and text across active *and* archived notes. Arrows to move, `↩` to open, `esc` to close, and a preview pane shows the highlighted note. Type `#label` to narrow to a label. Picking an archived note restores it. If nothing matches, `↩` creates a note titled with what you typed — `⌥↩` creates even when there are matches.
- **Floating windows** — a note stays above all other windows, follows you across Spaces and shows over full-screen apps (**Show Over Full-Screen Apps** turns that off). **Hide Notes While Screen Sharing** keeps notes off a shared screen; it is off by default.
- **Live Markdown** — `# heading`, `**bold**`, `*italic*`, `` `code` ``, `~~strike~~`, nested and numbered lists, tasks, quotes, code blocks, rules and tables. Markers show only where the caret is, and not at all in a note you are not editing. **Show Markdown Source** (`⌥⌘U`) shows the plain text.
- **Links** — bare URLs and `[text](url)` render as links. `⌘`-click one to open it, or click it in a note that isn't focused. Pasting a URL over selected text turns the selection into a markdown link.
- **Editor shortcuts** — `⌘B` / `⌘I` / `⌘E` wrap the selection in bold, italic, or code (press again to unwrap). `⌘↩` turns the current line into a task, then checks and unchecks it. `⇥` / `⇧⇥` indent and outdent list items. `↩` continues a list and exits it on an empty item.
- **More editor keys** — `⇧⌘X` strikethrough, `⌥⌘1`–`⌥⌘6` headings 1 to 6 (press again to remove), `⌥⌘K` link (wraps the selection, and takes a URL from the clipboard). Right-click the text for the same commands in a Format menu. Typing `[[` lists your notes and their aliases; picking one writes the link, `[[Title|alias]]` for an alias.
- **Rich paste** — text copied from a web page, mail or a word processor arrives as Markdown: links, bold, italic, strikethrough, headings, lists, quotes and code. Code, terminal output and spreadsheet cells paste exactly as copied, and text that is Markdown already is left alone. `⇧⌘V` (Paste and Match Style) always pastes plain text. A picture or file on the clipboard is saved as an attachment, unless the clipboard also holds text.
- **Note menu shortcuts** — in the focused note: `⌘1`–`⌘7` pick the colour, `⌘M` collapses or expands, `⌘W` archives (with an undo toast), `⌥⌘F` toggles float on top, `⌘F` finds in the note, `⌥⌘L` opens the label list, `⌘K` opens a searchable list of every command (↑↓ to move, Return to run, Esc to close).
- **Height follows the text** — a note grows and shrinks with what you write, down to the size a new note opens at and up to 60 % of the screen height, with its top edge fixed. Drag its edge to set a size yourself and it stops following; Note > Fit to Text (or ⌘K, "Fit to Text") makes it follow again. The setting is kept per Mac, never in the note file.
- **Footer on hover** — the date and the tag button show while the pointer is over a note or the note is key; label chips always show.
- **Aliases** — an Obsidian `aliases:` property (a list or a single value) lets the quick switcher and `[[wiki links]]` find a note by those names too. Sticky Notes only reads it.
- **Text size** — `⌘+` / `⌘-` / `⌘0` resize body text across every note (11–18pt), remembered between launches.
- **Task progress** — notes with checkboxes show a `2/5` count in the notes panel and quick switcher.
- **Collapse / expand** — double-click a note's header to collapse it into a slim title bar; double-click again to expand.
- **Color picker** — 7 vibrant pastels (yellow, pink, orange, green, blue, purple, gray).
- **Auto-fade** — notes dim when not focused, snap back to full opacity on hover or focus.
- **Dark mode** — notes follow the system appearance, with deep desaturated paper rather than dimmed pastels. The stored color name doesn't change, so a note is the same color on a light Mac and a dark one.
- **Tidy desk** — dragging a note snaps it to screen edges and to nearby notes (hold `⌥` to place it freely). **Arrange Notes** in the menu bar packs everything into a grid or a cascade.
- **Float level** — per note, with the pin button or `⌥⌘F`: float above every app (the default) or stick to the desktop, classic-Stickies style. **Float All Notes** and **Put All Notes on Desk** move every note at once, and `⌥⌘T` makes a note translucent.
- **Auto-save** — every edit, move, resize, recolor, and collapse is debounced and persisted to disk as a per-note Markdown file.
- **Notes panel** — lists every active and archived note with previews, plus search, a label filter, and sorting by last edited / created / title / color. `↩` opens the selected note, `⌘⌫` archives it. Restore or permanently delete archived notes.
- **Labels** — tag a note by typing `#label`, with autocomplete. Hide a whole label's notes from the menu bar (**Show Labels**) to put `#work` away for the evening without archiving anything.
- **iCloud Drive sync** — opt in from Settings to sync notes across your Macs through iCloud Drive.
- **Obsidian vault mode** — point Settings at a vault (or any folder Obsidian opens) and the notes are `.md` files with YAML frontmatter, editable from Obsidian and synced back live.
- **Daily note** — open today's Obsidian daily note as a floating window; it rolls over to the new day on its own.
- **Launch at login** — toggle from Settings.
- **Recoverable delete** — "Delete permanently" moves a note to a **Trash** tab in the notes panel, where it stays put-back-able for 30 days before being swept on launch.
- **Conflict-safe sync** — a Mac that did not edit a note never writes it, even with the app open on two Macs. When two Macs did edit the same note before syncing, no version silently wins: a merge leads with the newest, appends every other version's text under a dated divider and unions the labels. A note with versions this Mac may not merge on its own shows a small merge mark; click it, or use **Note > Merge Other Versions**.
- **Accessibility** — icon-only controls carry VoiceOver labels, and Reduce Motion and Reduce Transparency are respected: animations become instant, and unfocused notes stay fully opaque.
- **Local-first storage** — notes are plain files under `~/Library/Application Support/StickyNotes/` (or your iCloud Drive folder / Obsidian vault).

## Install

Download the latest `.dmg` from the [Releases](../../releases) page, open it, and drag Sticky Notes into `Applications`.

The app is signed and notarized, so it opens without a Gatekeeper warning, and it updates itself: choose **Check for Updates…** in the menu bar menu. To try beta versions too, turn on **Receive Beta Updates** in Settings → General; it is off by default, and you can turn it off at any time. See [docs/updates.md](docs/updates.md) for how releases and updates work.

The first time you trigger a global hotkey, macOS may ask you to grant Accessibility permission. Without it the hotkeys silently do nothing — Sticky Notes shows a warning in its menu until it's granted, and clicking that warning opens the right System Settings pane.

## Build from source

Requirements: macOS 13+, Xcode 15+ (or matching Swift toolchain).

```bash
git clone https://github.com/ronicayu/sticky-notes.git
cd sticky-notes

# Run during development (no .app bundle, runs the binary directly)
swift run

# Produce a distributable .app bundle in ./build
./scripts/build-app.sh

# Install
cp -R build/StickyNotes.app /Applications/
```

## Automation

Sticky Notes registers a `stickynotes://` URL scheme, so Raycast, Alfred, Shortcuts, or a shell script can drive it:

```bash
open "stickynotes://new?text=buy%20milk&color=blue&labels=home,errands"
open "stickynotes://new?title=Standup&body=blocked%20on%20the%20migration"
open "stickynotes://search?q=groceries"   # opens the quick switcher, pre-filled
open "stickynotes://daily"                # opens today's daily note
```

`text` and `body` are interchangeable, as are `search` and `find`. Labels are normalized the same way typed ones are, unknown parameters are ignored, and `+` decodes as a space.

There's also a **New Sticky Note** entry in every app's Services menu that turns the current selection into a note, and `⌥⌘⇧V` makes a note from the clipboard — including images, which are saved as attachments.

Services and the URL scheme both need the built `.app` bundle; neither works under bare `swift run`, which has no `Info.plist` for the system to read.

## Settings

Open with `⌘,` or **Settings…** in the menu bar. Three panes:

- **General** — default note color, launch at login, and rebindable hotkeys for every global shortcut.
- **Storage** — where notes live: local, iCloud Drive, or an Obsidian vault. Notes are Markdown files in all three.
- **Daily note** — the vault-relative path pattern and optional template.

Hotkeys are registered through `KeyboardShortcuts` and persisted to `UserDefaults`.

## Storage layout

```
~/Library/Application Support/StickyNotes/      (or iCloud Drive root, or <vault>/StickyNotes/)
├── notes/
│   └── {yyyy-MM-dd HHmmss}-{id6}.md   # one file per active note
├── archive/
│   └── {yyyy-MM-dd HHmmss}-{id6}.md   # archived notes (closed via the × button)
├── attachments/             # images and files pasted into notes
└── .trash/
    └── {yyyy-MM-dd HHmmss}-{id6}.md   # deleted notes, purged after 30 days
```

`{id6}` is the first six hex characters of the note's id; the full id is in the frontmatter. Each file holds the note's metadata (size, color, labels, float level, timestamps) in YAML frontmatter and its text as plain Markdown, so Obsidian can open the folder as a vault. Files are written atomically and per-note, and edits made outside the app are picked up live. Where a note's window sits, and whether it is collapsed, is kept per Mac in `layout.json` next to the notes folder in `~/Library/Application Support`, never in the synced files, so moving a note rewrites nothing in your vault.

Switching storage (this Mac, iCloud Drive, a vault, and back) copies everything: active and archived notes, the trash with each note's deletion date, and `attachments/`. Nothing in the folder you leave is changed. A note the new folder already has is merged with, not overwritten, and the more recent archive, restore or delete of it stands. An attachment whose name is taken by a different file is kept under a new name and the copied notes' links are changed to match. One message says what was moved.

Earlier versions stored notes as `{uuid}.json` outside a vault. On first launch the app converts those files in `notes/`, `archive/` and `.trash/` to Markdown in place: it writes the `.md`, checks that it reads back as the same note, and only then deletes the JSON. The JSON files are never deleted: they move to `.converted-json/` in the storage folder, which neither version loads. A file that cannot be converted is left where it is and reported from the menu bar. Two `.md` files that carry the same `id` (Obsidian's "Make a copy" does this) become two notes: the copy gets a new `id` line and nothing else in it changes.

**Update Sticky Notes on every Mac that shares the iCloud folder before launching the new version on any of them.** A Mac still on the old version keeps writing `.json` notes; the new version does not convert those while it runs, shows "Notes from an older version are waiting" in the menu bar, and converts them at the next launch.

## License

[MIT](LICENSE)
