# Sticky Notes: world-class UX and UI review

Reviewed: `ronicayu/sticky-notes` at v0.12.0 (`9928ca5`), 2026-12-19. No code was changed.

How to read the evidence labels:

- **Checked (code)**: I read the lines cited.
- **Checked (probe)**: I ran the behaviour in a throwaway copy of the repository, through `MarkdownEditorController`, and the result is quoted.
- **Checked (render)**: an offscreen render of the real `NoteWindowController`, saved in `shots/` beside this file.
- **Guess**: reasoned from AppKit behaviour, not observed.

One limit applies to the whole review. The Mac's screen was locked during the session, so `screencapture` failed and no window could become key. I built and launched the app on a throwaway vault and read its windows from the window server, but I could not observe full-screen Spaces, Mission Control, Stage Manager or live IME typing. Those items are marked Guess and listed as a manual test matrix in section 2.

## 1. Verdict

Sticky Notes is ahead of every benchmark app on data safety, sync merging, Obsidian compatibility and search. It is behind the best on the two things a person touches every minute: the text editor and the note window itself. The storage layer is world-class; the editing surface is a good prototype.

Five changes close the gap, in this order:

1. **Rebuild list editing and block rendering in the editor (L).** Nested lists are almost invisible (7 pt per level), wrapped lines misalign, Return, Tab and Backspace have at least eight wrong behaviours, and quotes, code blocks, rules, tables and h4–h6 are unstyled. Keep `NSTextView` on TextKit 1; replace the line-regex logic with a block model. Section 3.
2. **Make "on top" a visible, controllable state (M).** Floating works at the window-server level, but the control is hidden in the colour menu, the app's own Settings and Notes windows open underneath the notes, there is no translucency, and a click on a note activates the app. Section 2.
3. **Capture straight into the body, on a hotkey that does not steal Save As (S).** A new note focuses the title field, and the default hotkey is ⇧⌘S. Antinote and Raycast Notes put the caret in the text on ⌥A / ⌥N. Section 4.1.
4. **Fix legibility and hit targets (S–M).** Chrome buttons are 13 × 13 pt, list numbers and bullets draw at 28 % opacity, the footer date at 40 % and 10 pt, and the title is the same style as an H1. Sections 4.3–4.5.
5. **Let a note fit its text (M).** Notes open at 240 × 200 and never grow; the footer always takes 30 pt. The welcome note already clips its last paragraph. Section 4.6.

None of the owner's constraints (plain Markdown files, Obsidian compatibility, AppKit, few dependencies) blocks world-class quality. I recommend keeping all four.

## 2. Must-have 1: notes shown on top

### What the app does today

| Fact | Evidence |
|---|---|
| Every note is a borderless `NSWindow` at level `.floating` with `[.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]`. | Checked (code): `NoteWindow.swift:61-66, 68-83`. Checked (launch): the window server reports layer 3 for both notes I opened. |
| A note can instead "stick to the desktop": level `desktopIconWindow + 1`, `[.stationary]`, one Space only. | Checked (code): `NoteWindowController.swift:865-874`. |
| The choice is per note, stored in the synced frontmatter (`float:`), toggled by ⌥⌘F or inside the palette button's menu. | Checked (code): `NoteMenu.swift:89, 140-142`; `NoteWindowController.swift:236-238, 833-847`. |
| Collapsed notes fade to 70 % when not key and not hovered; expanded notes never fade. | Checked (code): `NoteWindowController.swift:1015-1025`. |
| ⇧⌘H hides and shows all notes. | Checked (code): `KeyboardShortcutNames.swift:6`. |

So the literal requirement, "显示在桌面最上方" read as "above other windows", is met: a floating note stays above normal windows of every app, on every Space, and over full-screen apps, and stays there after a click into another app (level-based, so focus does not matter).

### What is missing or rough

| # | Finding | Evidence | Size |
|---|---|---|---|
| T1 | **The app's own windows open under the notes.** The Notes panel and Settings are normal-level titled windows, centred on screen; any floating note in the middle of the screen covers them. | Checked (code): `NotesPanelController.swift:60-69`, `SettingsWindowController.swift:67-76` set no level. | S |
| T2 | **The float state is hidden.** It lives in a menu behind a palette icon whose tooltip is "Color and float level". Nothing on a note shows whether it floats. Tot made the same mistake and has a support article about it. | Checked (code): `NoteWindowController.swift:236-238`. Tot: https://iconfactory.happyfox.com/kb/article/62-floating-window | S |
| T3 | **No way to see through a floating note.** Always-on-top costs screen space. Collapse and hide-all exist; per-note translucency (Stickies ⌥⌘T) does not, and expanded notes never dim. | Checked (code): `NoteWindowController.swift:1018`. Stickies: https://en.wikipedia.org/wiki/Stickies_(Apple) | S |
| T4 | **A click on a note activates Sticky Notes.** The note is an `NSWindow`, not a non-activating `NSPanel`, so the app you were in loses its active state each time you jot something. Raycast Notes and Spotlight-style panels take key without activating. | Checked (code): `NoteWindow.swift:3, 69-74`. Effect on the other app: Guess. | M |
| T5 | **Notes panel and Settings do not join full-screen Spaces.** From a full-screen app, ⇧⌘L likely switches Space. Antinote is criticised for exactly this. | Guess, from T1's code: neither window sets a collection behaviour. | S |
| T6 | **A note can sit at 70 % opacity when activation is refused.** The activating path relies on `windowDidBecomeKey` to raise alpha; only the non-activating path calls `refreshAlpha()`. | Checked (launch): expanded welcome note reported alpha 0.70 with the screen locked. Checked (code): `NoteWindowController.swift:418`, `DeskController.swift:258-267`. How often this happens with the screen unlocked: Guess (macOS 14+ can decline `activate`). | S |
| T7 | **No "all notes" switch.** Float is per note only. Moving ten notes to the desktop for a presentation takes ten toggles. | Checked (code): `NoteMenu.swift:140-142` is the only setter. | S |
| T8 | **Notes always show over full-screen apps.** Decision D6 turned this on with no off switch. Notes over a full-screen film or a shared Keynote are unwanted. | Checked (code): `NoteWindow.swift:63`. | S |
| T9 | **Private notes appear in screen sharing.** No `sharingType` option. | Checked (code): no `sharingType` in `Sources/`. Whether macOS 15+ capture still honours `.none`: Guess, test before promising it. | S |

### The ambiguity, and the model I recommend

"显示在桌面最上方" can mean (a) above all windows or (b) fixed on the desktop itself. The app already has both as levels. Keep both and make **Float** the default, because (a) is the plain reading of 最上方 and it is what Stickies, Antinote, Tot and Raycast Notes call the feature.

Recommended model: **two states, one visible pin, one master switch.**

- **Float** (default): above all windows, all Spaces, over full-screen apps.
- **Desk**: on the wallpaper, under every window.
- A **pin button** in the note chrome shows and toggles the state (filled pin = Float). ⌥⌘F stays.
- The menu bar gets **Float All / Send All to Desk**, and **Show over full-screen apps** (on by default).
- **Translucent** per note, ⌥⌘T as in Stickies: about 60 % when the pointer is outside, opaque on hover or focus.
- The app's own windows (Notes panel, Settings, alerts) open at `.floating` with `.fullScreenAuxiliary` and `.moveToActiveSpace`, so they always land above the notes and on the current Space.

I do not recommend a third "normal window" level. It gives a note that gets lost behind other windows, which is the problem a sticky note exists to remove.

T4 (non-activating panel) is the one item with real risk. `NoteWindow.performKeyEquivalent` routes shortcuts through `NSApp.mainMenu` (`NoteWindow.swift:89-92`), and the find bar, Services and Writing Tools all assume an active app. Prototype it on a branch and test IME, ⌘-shortcuts, find and undo before committing.

### Manual test matrix (could not run: screen locked)

| Scenario | Expected | Status |
|---|---|---|
| Click into another app | Floating note stays above | Checked (code), level-based |
| Another app in full screen | Note visible; typing in it does not switch Space | Guess |
| ⇧⌘L / ⌘, from a full-screen Space | Panel opens on that Space, above notes | Guess: fails today (T1, T5) |
| Mission Control | Notes stay put (`.stationary`), not shown as tiles | Guess |
| Stage Manager on | Notes stay across stages; clicking one does not pull a stage forward | Guess |
| Switch Space | Floating notes follow; Desk notes stay | Checked (code) |
| Click wallpaper to show desktop | Desk notes stay visible | Guess |
| Screen sharing | Notes hidden when the option is on | Not built |

## 3. Must-have 2: a Markdown editor that is good to use

The owner's complaint is accurate. Tab does indent a list item, but the result does not look or behave like a nested list. `shots/editor-light.png` shows every point in the rendering table below.

### 3.1 Rendering gaps

| # | Gap | Cause | Should be |
|---|---|---|---|
| R1 | Nested items indent by about 7 pt per level. | Indentation is the drawn width of two spaces; depth is never read. `firstLineHeadIndent` is always 0. `MarkdownStyler.swift:504-518, 522-530`. Checked (probe): all three depths report `firstIndent=0 headIndent=14`. | 18–20 pt per level from the paragraph style; leading whitespace hidden. |
| R2 | Wrapped lines of a nested item hang left of the item's text. | `headIndent` is the constant 14 (bullets) or `markerLen × 8` (ordered) at every depth. Same lines. Checked (render). | Hanging indent = depth indent + measured marker width. |
| R3 | Lists are set tighter than prose. | The list paragraph style is a fresh `NSMutableParagraphStyle()`; it drops `lineHeightMultiple` 1.14 and spacing 4. `MarkdownStyler.swift:526-529`. Checked (probe): `lineMult=0 paraSp=0`. | Derive from `bodyParagraphStyle()`. |
| R4 | A wrapped task runs under its checkbox; nested tasks barely indent. | Checkbox items return early and get no paragraph style. `MarkdownStyler.swift:487-490, 227-264`. Checked (render). | Same hanging indent as bullets. |
| R5 | Bullets are a grey hyphen; numbers are grey at 28 % opacity. | The marker is only recoloured. `MarkdownStyler.swift:69-73, 524`. | Draw `•` (glyph substitution in the existing layout delegate); numbers in secondary ink with tabular digits. |
| R6 | Done tasks look like open tasks. | No styling of the text after `[x]`. `MarkdownStyler.swift:243-263`. | Secondary ink; strikethrough optional. |
| R7 | `+` bullets, `1)` lists, `* [ ]` tasks are plain text. | Hard-coded prefixes `- `, `* `, digits + `.`; checkbox regex accepts `-` only. `MarkdownStyler.swift:134, 504, 532-543`. Checked (probe). | Take the marker from the AST. |
| R8 | Quotes, fenced code, rules, tables and h4–h6 are unstyled source. | `StylingVisitor` visits only Heading (levels 1–3), ListItem, Strong, Emphasis, Strikethrough, Link, InlineCode. `MarkdownStyler.swift:437-629, 453-461`. Checked (probe and render). | Quote: bar + indent. Code block: monospace on a tinted block. Rule: drawn line. Table: monospace, no reflow. h4–h6: bold body size. |
| R9 | The note title and an H1 are the same style. | Both are `baseFontSize + 7`, bold. `NoteWindowController.swift:106-108`, `MarkdownStyler.swift:454`. Checked (render). | H1 +4, H2 +2, H3 +1; add space above headings. |
| R10 | The caret walks through six invisible characters before a task's text. | The `- [ ] ` prefix is painted clear, not collapsed. `MarkdownStyler.swift:255`. | Treat the prefix as one unit: one arrow press crosses it, one Backspace removes it. |
| R11 | Text jumps sideways when the caret enters a heading, and during a drag-selection as markers appear. | Any selection that touches an element's scope reveals its markers. `MarkdownStyler.swift:210-223`. | Reveal only for a caret or a selection inside the element; freeze visibility during a mouse drag. |

### 3.2 Editing gaps

| # | Gap | Cause | Should be |
|---|---|---|---|
| E1 | Return with text selected keeps the selection. Probe: `- foo bar` with `foo` selected gives `- ⏎- foo bar`. | Inserts at `selection.location` with length 0. `MarkdownEditorController.swift:451-455`. | Replace the selection. |
| E2 | Return with the caret before or inside the marker splits it. Probe: `⏎- - foo` and `-⏎-  foo`. | Same code; no check of caret column. | At line start: insert an empty item above. |
| E3 | Return on an empty nested item leaves the list completely. Probe: `- a⏎  - b⏎⏎`. | The whole prefix including indentation is removed. `MarkdownEditorController.swift:441-448`. | Outdent one level per Return; leave the list only at depth 0. |
| E4 | Ordered lists are never renumbered. Probe: Return after item 1 of 3 gives `1. 2. 2. 3.`; Tab on item 2 gives a nested `2.`. | Only the new item's number is computed. `MarkdownEditorController.swift:416-428`; `MarkdownEditing.swift:24-28`. | Renumber the siblings after insert, delete, indent and outdent. |
| E5 | Tab has no depth limit. Three Tabs give six spaces, which CommonMark reads as a continuation or code, not a list. | Unconditional two-space prefix. `MarkdownEditing.swift:19, 24-28`. Checked (probe). | At most one level deeper than the item above. |
| E6 | Two-space indentation is not a child of `1. ` in CommonMark (three are needed), and Obsidian nests reliably only with tabs or four spaces. | `indentUnit = "  "`. `MarkdownEditing.swift:19`. Obsidian: https://forum.obsidian.md/t/list-items-indented-inconsistently-in-live-editor-when-indentation-is-2-spaces/74415 | Indent with a tab character (Obsidian's default); read tabs, 2 and 4 spaces. Decision D-E1. |
| E7 | Backspace has no list behaviour. | `doCommandBy` handles Return, Tab and Shift-Tab only. `MarkdownEditorController.swift:309-356`. | At the start of an item's text: first press removes the marker and keeps the indent, second press outdents. |
| E8 | `+` bullets and quotes do not continue on Return. | Bullet regex is `[-*]`; no quote case. `MarkdownEditorController.swift:401`. Checked (probe). | Continue both; empty quote line exits. |
| E9 | Tab, ⌘B, ⌘I, ⌘E and ⌘↩ replace the entire note text as one edit. This forces a full restyle and stores the whole note in each undo step; the caret position after undo is not controlled. | `TodoTextView.apply`. `CheckboxAttachment.swift:253-265`. Checked (code). Caret jump on undo: Guess (the undo manager needs a window; not run). | Apply the minimal changed range. |
| E10 | Return on an empty item is two undo steps. | Marker removal and the newline are separate `shouldChangeText` calls. `MarkdownEditorController.swift:444-448`. Guess on grouping. | One undo group per key press. |
| E11 | No link shortcut (⌘K), no strikethrough or heading shortcuts, no wrap-on-type (`*` with a selection), no `[[` completion. | Only B, I, E and Return are handled. `CheckboxAttachment.swift:220-237`. Checked (code). | Add ⌘K, ⇧⌘X, ⌥⌘1–3 (Raycast's set), wrap-on-type, `[[` completion from note titles. |
| E12 | Paste is plain text only. Rich text from a web page loses its lists and links. | `isRichText = false` and `super.paste`. `CheckboxAttachment.swift:164-190`. | Convert pasted HTML/RTF to Markdown (Tot does); ⇧⌘V stays plain. |
| E13 | Unfinished pinyin can be saved to the file. | `textDidChange` calls `onTextChange` before the marked-text guard; the document saves 0.5 s later. `MarkdownEditorController.swift:252-254`; `NoteDocument.swift:51`. Checked (code); not observed live. | Do not hand marked text to the document; skip the slash and label triggers while composing. |
| E14 | Checkbox has an I-beam cursor and no right-click menu anywhere in the note. | No cursor rects or `menu(for:)` in `Sources/`. Checked (code). | Arrow cursor over the box; a context menu with the Markdown commands. |

Restyling is deferred during IME composition (`MarkdownEditorController.swift:138-139`), which is the right design and should be kept.

### 3.3 Performance on long notes

The incremental restyler works on blank-line-delimited paragraphs. A checklist with no blank lines is one paragraph, so every keystroke restyles the whole list; any ``` in the note turns incremental styling off (`MarkdownRestyler.swift:42-51, 100-104, 231-248`).

Checked (probe; Debug build, no window, so absolute numbers are pessimistic and only the ratios are reliable):

| Note | Per keystroke | Restyle mode |
|---|---|---|
| 62 KB, 1,500 short paragraphs | 55 ms | incremental |
| Same plus one code fence | 247 ms | full, every time |
| 206 KB, one 3,000-item list | 897 ms | full, every time |

At about 0.3 ms per list line, a 100-item checklist costs roughly 30 ms per keystroke in Debug. Ordinary sticky notes are fine; long checklists and notes with code blocks are not. The fix is the same block model the list work needs: restyle the edited block and its list, and track fence state per block.

### 3.4 Architecture: three options

| | A. Keep `NSTextView` + TextKit 1, add a block model | B. Move to TextKit 2 | C. Embed CodeMirror 6 in `WKWebView` |
|---|---|---|---|
| Gets nested lists right | Yes, we write the rules (about 400 lines of pure functions) | Same work as A | Yes, from `@codemirror/lang-markdown` |
| Marker hiding | Works today (`shouldGenerateGlyphs`) | No counterpart; Apple DTS says to draw custom layout fragments and move the caret yourself: https://developer.apple.com/forums/thread/776824 | Must be written as decorations (Obsidian's are closed source) |
| IME (pinyin) | System-quality | Open marked-text bug with Chinese keyboards (FB13789916): https://github.com/krzyzanowskim/STTextView | Known CM6 IME bugs: https://discuss.codemirror.net/t/chinese-ime-punctuation-input-loses-every-other-keypress-requires-2-presses-per-character/9741 |
| Find bar, Services, Writing Tools, VoiceOver | Kept | Mostly kept | Lost or rebuilt |
| Cost per note window | One text view | One text view | One web view each |
| Existing 1,200 tests | Kept | Editor and styler tests rewritten | Editor tests discarded |
| Size | L | L, plus high risk | L, plus a JS toolchain |
| Constraint cost | None | None | Breaks "AppKit, few dependencies" in practice |

Sources on TextKit 2 maturity: https://mjtsai.com/blog/2025/08/15/textkit-2-the-promised-land/ and https://blog.krzyzanowskim.com/2025/08/14/textkit-2-the-promised-land/.

**Pick: A.** TextKit 2 removes the one API the live preview depends on and brings a Chinese-input bug. CodeMirror gives list behaviour for free and takes away native text, in an app that opens a window per note. The problems in 3.1 and 3.2 are not limits of `NSTextView`; they come from deciding list behaviour with regular expressions on one line at a time.

Shape of A:

1. **`MarkdownBlocks`**: from the swift-markdown AST, one record per line: kind, depth, marker range, content start, ordinal, parent. Pure, testable, no AppKit.
2. **`ListEditing`**: pure functions `(text, selection, key) → minimal edit` for Return, Tab, Shift-Tab and Backspace, with renumbering. Replaces `handleListContinuation` and the regex helpers. Table-driven tests, one row per case in 3.2.
3. **Styler** reads depth and marker from the block records: paragraph indents, hidden leading whitespace, `•` substitution, quote, code block, rule, table.
4. **Minimal-range edits** everywhere, one undo group per key.
5. **Restyler** works per block and per list.

Risks: glyph substitution and hidden indentation interact with caret movement (R10 needs the same care); renumbering must not fight a file edited in Obsidian at the same time, so renumber only the list the caret is in, on the person's own edit.

## 4. Other UX and UI findings, by user impact

### 4.1 Capture (high)

- A new empty note puts the caret in the **title** (`DeskController.swift:363-367`). Naming a thought before writing it is a decision the best capture apps remove: Antinote, Stickies, Tot and Raycast Notes all start in the text. Recommended: caret in the body; the title field stays optional; the collapsed bar and the switcher fall back to the first line (the collapsed bar already shows "Untitled", `NoteWindowController.swift:78`). Size S. Decision D-C1.
- The default new-note hotkey is **⇧⌘S**, "Save As…" in most apps, and ⇧⌘F, ⇧⌘L and ⇧⌘H are also taken; the app's own `HotkeyAdvice.swift:49-58` lists the conflicts. Antinote uses ⌥A, Raycast ⌥N. Recommended defaults: ⌃⌥N new, ⌃⌥F find, ⌃⌥L panel, ⌃⌥H hide. Size S. Decision D-C2.

### 4.2 Discoverability of commands (high)

The app is `LSUIElement`, so its Note, Edit and View menus are never visible, and a note has no context menu (Checked (code): no `menu(for:)` or `rightMouseDown` in `Sources/`). Every shortcut in `NoteMenu.swift:78-95` must be learned from the README. Raycast Notes solves this with ⌘K, an action panel that lists every action with its shortcut (https://manual.raycast.com/notes). Recommended: the Note menu as a right-click menu on the note (S), then a ⌘K panel reusing the quick switcher's list (M).

### 4.3 Window chrome (high)

- Chrome buttons are **13 × 13 pt** with 9 pt symbols and 6 pt gaps (`NoteWindowController.swift:353-366, 609`). Each is a smaller target than a macOS window's traffic-light button. Keep the glyphs small and make the hit areas 24 × 22.
- The **trash icon archives** (`NoteWindowController.swift:232-235`). Use `archivebox`, or `xmark` with the tooltip "Archive".
- The **palette icon hides float** (T2). Split it: palette for colour, pin for float.
- No way to resize from the left or top edge is signalled; the grip is an 18 pt corner (`NoteWindowController.swift:369-372`). Guess: edge resizing works because the style mask is `.resizable`; verify.

### 4.4 Typography (medium)

- Body is SF 13 at line-height 1.14 (`MarkdownStyler.swift:49-50`). For Chinese text this is tight; `shots/editor-light.png` shows the CJK paragraph. Use 1.3 for all text, or 1.35 when a paragraph contains CJK (my judgement; no benchmark figure was verified).
- A blank line plus 4 pt paragraph spacing gives large gaps between blocks while list rows are packed (R3). After R3, drop paragraph spacing to 2 pt inside lists and 6 pt between blocks.
- Title equals H1 (R9).
- Inline code is 12 pt in plum on every paper (`MarkdownStyler.swift:75-79, 625`); add a tinted rounded background so it reads as code on pink and purple.

### 4.5 Colour, contrast and dark mode (medium)

- Seven pastels and their dark papers are well judged (`shots/color-light-0-yellow.png`, `shots/color-dark-6-gray.png`). Keep seven.
- Low-contrast ink: markers 28 % black (`MarkdownStyler.swift:72`), footer date 40 % at 10 pt (`Appearance.swift:38-40`, `NoteWindowController.swift:301`). List numbers are content, not syntax. Raise list markers and the date to at least 55 %.
- The checked box is one fixed blue on all seven papers (`CheckboxAttachment.swift:61`). On blue paper it is weak. Use the paper's own ink (dark fill, paper-coloured tick).
- No handling of Increase Contrast (Checked (code): not referenced in `Sources/`).

### 4.6 Note size and footer (medium)

- New notes are 240 × 200 (`NotePlacement.swift:12`) and never follow their text. Recommended: grow in height with the text up to about 60 % of the screen, until the person resizes by hand. Size M.
- The footer (date, label chips, tag button) permanently takes 30 pt (`NoteWindowController.swift:392-395`), 15 % of a default note. `shots/welcome-done.png` shows the welcome note's last paragraph cut by it. Show the footer on hover and focus, like the chrome buttons; keep label chips visible only when the note has labels.

### 4.7 Animation (medium)

- Collapse and expand use `setFrame(_:display:animate:)` (`NoteWindowController.swift:1092-1105`), which blocks the main thread for the duration and uses AppKit's fixed curve. Animate with `NSAnimationContext` at 0.18 s ease-out so the note stays responsive.
- Appear (0.12 s, 98 % scale) and archive-to-menu-bar are right. Add a checkbox tick animation (0.12 s) and strike-through sweep; these are the moments people notice.

### 4.8 First run (medium)

The self-ticking welcome note is better than anything in the benchmark. Three flaws: the note opens too small for its text (4.6), it teaches ⇧⌘S (4.1), and T6.

### 4.9 Obsidian side (medium)

Files are named `{date time}-{id6}.md` and the title is a frontmatter key (`README.md`, Storage layout). In Obsidian the file list, link completion and graph show timestamps. Recommended: also write the title into `aliases:` so `[[Groceries]]` resolves in Obsidian; do not rename files, which would churn iCloud. Size S. The frontmatter writer already preserves foreign `aliases` (`MarkdownFile.swift:4`), so check for merge rules first.

Typing `#label` and accepting the completion deletes the tag from the body and moves it to frontmatter (`MarkdownEditorController.swift:688-703`). In Obsidian an inline tag stays where it was typed. This is surprising but consistent; leave it and state it in the welcome note.

### 4.10 Search and switcher (low)

The quick switcher is at benchmark level: fuzzy titles and labels, substring body, preview, create-on-miss. Missing: pinned notes with a ⌘1–9 jump, as in Raycast Notes. Low priority.

### 4.11 Accessibility (low, already good)

VoiceOver labels, checkbox elements, Reduce Motion and Reduce Transparency are handled. Open: contrast (4.5), target size (4.3), Increase Contrast.

## 5. Benchmark

Ratings were fetched on 2026-12-19. Reddit blocked fetching, so there is no Reddit evidence. Where a store page showed too few ratings, that is stated instead of a number.

| App | Rating or reputation | Take | Avoid |
|---|---|---|---|
| **Antinote** (macOS, $5) | Setapp 99 % from 288 ratings, v2.1.2: https://setapp.com/apps/antinote | One hotkey to typing. ⌘⇧M cycles a line through checkbox, bullet, number. Tab and Shift-Tab nest. Checked items can sink to the bottom. Paste strips formatting. Pin above windows. Recoverable trash. https://antinote.io/user-manual | Hides when another app is full screen. SQLite store, not files. |
| **Apple Stickies** (built in) | The reference since 1994: https://support.apple.com/guide/stickies/welcome/mac | Float on Top ⌥⌘F and Translucent ⌥⌘T per note. Double-click the title bar to collapse. Tab and Shift-Tab indent lists. "Use as Default" makes the current note the template. Arrange By colour, content or date. | No global hotkey, no search, private store, formatting through the Fonts panel. |
| **Raycast Notes** (macOS, free up to 5 notes) | First-party: https://www.raycast.com/blog/raycast-notes; no separate rating found | One window that floats over everything. Esc drops focus without closing. ⌘K action panel lists every action. ⌘↩ toggles a task. ⌥⌘1–3 headings. ⌘0–9 pinned notes. Recently Deleted. https://manual.raycast.com/notes | One note visible at a time. Five-note limit. |
| **Tot** (Iconfactory, free + $19.99) | MacStories review: https://www.macstories.net/reviews/tot-review-collect-and-edit-bits-of-text/; Mac App Store 4.0 from 12 ratings (TR storefront) | Seven colour dots as a hard limit. Rich text pasted in becomes Markdown. Floating window; shows over full screen since 2.1. Word and character counts. | Float toggle exists only in the Window menu. |
| **SideNotes** (Apptorium, $19.99) | US store shows too few ratings; https://www.producthunt.com/products/sidenotes-3 | Screen-edge drawer with a hot side. Markdown markers hidden by default with one shortcut to show them. Folding. | Reported slow launch. |
| **Bear** (editor reference) | App Store 4.7 from 6.9K ratings: https://apps.apple.com/us/app/bear-markdown-notes/id1016366447 | Markers hidden except near the caret. ⌘L bullet, ⌘T todo, ⌘1–6 headings. Own parser, fast on very long notes: https://blog.bear.app/2023/08/behind-the-scenes-of-the-journey-to-bear-2/ | Dropped hanging bullets and users asked for them back: https://community.bear.app/t/please-bring-back-hanging-bullets-and-checkboxes/10679 |
| **Obsidian Live Preview** (editor reference) | The live-Markdown reference: https://obsidian.md/help/edit-and-read | Syntax appears when the caret enters the element. Return on an empty item removes the marker; Backspace after a marker first turns it into spaces. https://github.com/codemirror/lang-markdown | Two-space nesting renders inconsistently. |
| **Microsoft Sticky Notes** (new, Windows) | Poorly received at rollout: https://www.gizchina.com/2024/08/09/microsofts-sticky-notes-update-why-users-are-not-happy/ | Global hotkey. Ctrl-Tab cycles notes. Capture a window with a link back to its source. | Slower than the old app, tied to OneNote, lost notes, no font size. |
| **Apple Quick Note** | Built in: https://support.apple.com/guide/notes/apdf028f7034 | A choice between "resume last note" and "always new". | Tied to Apple Notes. |

Not included for lack of credible ratings: the Mac App Store "Sticky Notes + Widget" apps, Stick-ies, FiveNotes, Unclutter.

Three patterns recur in the highest-rated apps and are absent here: the caret lands in the text, list keys behave like an outliner, and the always-on-top state is one visible toggle.

## 6. Proposed plan

```mermaid
flowchart LR
  P0[Phase 0: quick wins] --> P1[Phase 1: editor core]
  P0 --> P2[Phase 2: on top]
  P1 --> P3[Phase 3: editor polish]
  P1 --> P4[Phase 4: fit and finish]
  P2 --> P4
```

| Phase | Items | Size | Depends on |
|---|---|---|---|
| **0. Quick wins** | T1 app windows above notes · T6 alpha fix · E1, E2 Return bugs · E13 no marked text to the document · R3 list line height · 4.5 contrast values · 4.3 hit areas and archive icon · caret in body (D-C1) · new hotkey defaults (D-C2) | S each, M in total | D-C1, D-C2 |
| **1. Editor core** | `MarkdownBlocks` · `ListEditing` (E3–E8, E10) · minimal-range edits (E9) · list rendering R1, R2, R4, R5, R7, R10 · per-block restyle (3.3) | L | D-E1 |
| **2. On top** | Pin button and split palette (T2) · Translucent (T3) · Float All / Desk All (T7) · full-screen switch (T8) · panel and Settings on the active Space (T5) · screen-sharing option (T9) · non-activating panel prototype (T4) | M | D-T1; T4 is optional |
| **3. Editor polish** | Blocks R8 (quote, code, rule, table, h4–h6) · R6 done tasks · R9 heading scale · R11 marker reveal rules · E11 shortcuts and `[[` completion · E12 rich paste · E14 cursor and context menu | M | Phase 1 |
| **4. Fit and finish** | Auto-height (4.6) · footer on hover (4.6) · line height for CJK (4.4) · animation (4.7) · ⌘K action panel (4.2) · `aliases` (4.9) · welcome note rewrite (4.8) | M | Phases 1 and 2 |

Phase 1 is the one that answers the owner's complaint; start it right after Phase 0 and run Phase 2 beside it, since they touch different files.

### Decisions for the owner

| ID | Decision | Recommended default |
|---|---|---|
| D-T1 | Meaning of 显示在桌面最上方 | Float above all windows is the default; Desk stays as the second state; no "normal" level |
| D-E1 | Indent character for nested lists | Tab (Obsidian's default); 2 and 4 spaces are read and kept in files that already use them |
| D-E2 | Editor architecture | Option A: `NSTextView` on TextKit 1 with a block model |
| D-C1 | Caret in a new note | Body; title optional |
| D-C2 | Default global hotkeys | ⌃⌥N, ⌃⌥F, ⌃⌥L, ⌃⌥H; existing custom bindings are kept |
| D-W1 | Non-activating note panels (T4) | Prototype only; ship if IME, shortcuts and find pass |

## 7. Open questions

1. Does 最上方 also mean position, notes lined up along the **top edge of the screen**? Default: no; z-order only. If yes, add "Arrange: top row" to the existing Arrange menu (S).
2. Should floating notes show over **full-screen video and presentations**? Default: yes, with a menu-bar switch (T8).
3. Is **renumbering ordered lists** on edit acceptable in files Obsidian also edits? Default: yes, only in the list being edited.
4. May the note **grow by itself** as text is added (4.6)? Default: yes, until the person resizes it by hand.

## 8. Owner decisions (2026-12-19)

These replace the defaults in section 6 where they differ.

| ID | Decision |
|---|---|
| D-T1 | "On top" means floating above all windows (z-order only, no top-edge row). Desk stays as the second state. |
| D-E1 | Nested lists indent with Tab; files that already use 2 or 4 spaces keep them. |
| D-E2 | Option A: `NSTextView` on TextKit 1 with a block model. |
| D-E3 (new) | A "Show Markdown Source" toggle: one switch for all notes, in the menu bar menu and on an in-note shortcut, that shows every marker as plain source with no hiding. It belongs to Phase 1, because the block model owns marker visibility. |
| D-C1 | A new note puts the caret in the body; the title is optional. |
| D-C2 | **The default global hotkeys do not change.** Section 4.1's hotkey proposal is dropped. |
| T8 | Floating notes also show over full-screen video and presentations, with a menu bar switch. |
| Q3 | Ordered lists renumber within the list being edited. |
| Q4 | A note grows with its text until the person resizes it by hand. |
