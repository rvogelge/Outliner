# Outliner

A native macOS outliner. Every document is a Markdown file; the outline hierarchy is the folder structure.

## Build & run

```bash
./scripts/build-app.sh            # -> build/Outliner.app
./scripts/build-app.sh --install  # also copies it to ~/Applications
./scripts/make-package.sh         # -> dist/Outliner-<version>.pkg and .dmg for other Macs
```

Needs only the Xcode Command Line Tools (Swift 5.10+), macOS 14+.

## Installing on another Mac

`make-package.sh` builds a universal app (Apple silicon + Intel, macOS 14+) and wraps it two ways:

- **`Outliner-<version>.pkg`** – installer; puts Outliner.app into /Applications. Its Read Me step shows the
  complete manual.
- **`Outliner-<version>.dmg`** – disk image; drag Outliner onto Applications. Contains `Outliner Manual.pdf`.

The PDF and HTML manual are rendered from `Resources/Manual` by the app itself
(`Outliner --export-manual <out> Resources/Manual`), so they always match the manual inside the app.

The app is self-contained (manual included). It is signed ad hoc, not with an Apple Developer ID, so on another
Mac macOS asks once: open System Settings › Privacy & Security and click **Open Anyway** (for the installer and
again for the app). The version comes from `CFBundleShortVersionString` in `Resources/Info.plist`.

## Manual

`Resources/Manual/` holds the user manual as an Outliner document with chapters. It is bundled in the app and
copied to the top level of a root folder the first time Outliner opens it (once per folder, so a deleted manual
stays deleted). **Help › Outliner Manual** (⌘?) opens it or puts it back.

## How documents are stored

```
<root>/
  Projects.md          ← document "Projects" (first line: "# Projects")
  Projects/            ← its children
    Garden.md
    Outliner.md
  Inbox.md
  .outliner.json       ← sibling order (hidden)
```

- The first line of a document is its title, and the file name follows it (saved ~1 s after typing stops).
  `/` and `:` become `-`. If the name is taken at that level, the file keeps its old name and the status bar says why.
- Renaming in the navigator (double-click the name, or File › Rename) rewrites the title line. A single click only selects.
- **Open in Separate Window** (⌘O, toolbar, right-click) opens a document in its own window; any number can be open.
  The main editor shows a note for a document that has its own window, tree changes are passed on, and the windows
  reopen at launch. Esc / ⇧⌘L in such a window selects the document in the tree.
- Drag documents in the navigator to move them (between rows, or onto a document to make it a child). Dragging one
  out to Finder or Mail hands over its `.md` file.
- Renaming a `.md` file or a children folder in Finder renames its partner and the title line too.
- A folder without a matching `.md` shows as a folder node; its `.md` is created when you first type in it.
- The order of siblings is kept in a hidden `.outliner.json` per folder.
- Delete moves the file and its folder to the Trash.

## Keys

Help › Keyboard Shortcuts (⌥⌘K) lists every key in a searchable window; its menu section is read from the menus
themselves, so it always shows the shortcuts in use.

| Navigator | |
|---|---|
| ↑ ↓ ← → | move selection, collapse / expand |
| ⌘↑ / ⌘↓ | move document up / down among its siblings |
| ⌘← / ⌘→ | move document out a level / into the previous sibling |
| Return | edit the document |
| ⌘+ | new child document inside the selected one |
| ⌘N | new document below the selection |
| ⌘- (or ⌘⌫) | delete (asks first, then moves to the Trash) |

| Editor | |
|---|---|
| Esc | back to the navigator |
| ⌃⇥ | switch between navigator and document (also from the navigator; the tag list is skipped) |
| ⌘B ⌘I ⇧⌘X ⇧⌘C ⌘K | bold, italic, strikethrough, code, link |
| ⌘0 ⌘1 ⌘2 ⌘3 | body text, headings |
| ⇧⌘8 ⇧⌘7 ⇧⌘9 ⌘' ⌥⌘C | bullets, numbers, tasks, quote, code block |
| Tab / ⇧Tab in a list | indent / outdent |

Markdown markup is hidden except on the line with the caret. Hover a formatted word to see it with its Markdown markup.

The toolbar has buttons for new document, new child, delete, move up/down/out/in and Show in Finder.

## Mind maps

**Open as Mind Map** (right-click a document in the navigator, ⇧-double-click it, ⌃⌘M, or the toolbar button) opens a separate window with
that document in the centre and its sub-documents around it. File › Mind Map of All Documents shows the whole outline.
Several maps can be open. Every node is a document, so changes appear in the navigator and in all maps at once.

| Mind map | |
|---|---|
| click / double click (or Return) | select / edit the document in a panel on the right (Esc: back to the map) |
| Tab | new child node; while typing a title: keep it and add a child |
| ⌘N, ⌘+ | new node beside the selected one, new child |
| arrows | move the selection as seen on screen; away from the root unfolds, towards it folds |
| ⌘ + arrows | along the level: reorder; away from the root: into the previous sibling; towards it: out a level |
| ⌥⌘ + arrows | put a main branch on the left, right, top or bottom of the root |
| drag | onto a node: child; onto its edge: before / after it; a main branch to free space: that side of the root |
| Space, F2, ⌘-, ⌘C ⌘V ⌥⌘V ⌘D | fold, rename, delete, copy, paste, paste as child, duplicate |
| ⌃⌘S, ⌥⌘+ ⌥⌘- ⌥⌘0 ⌥⌘9 | show / hide the document, zoom in / out / actual size / fit |

On the right side, ⌘ + arrows work exactly as in the navigator; on the other sides they are turned to match the picture.
⌘ + arrow towards the root moves a main branch to the opposite side.

Maps and the navigator share one order (`.outliner.json`): main branches follow it clockwise from the top right
(right side top → bottom, bottom right → left, left side bottom → top, top left → right), each side keeping its number of
branches, so a reorder in the navigator moves a branch along the ring. Reordering in a map, or putting a branch on
another side, changes the navigator's order. Sides, folding and colours are kept outside the outline, in
`~/Library/Application Support/Outliner/Mind Maps/<root>-<hash>.json`; the order a map kept on its own in earlier
versions is no longer used. The layout of the former stand-alone Mindmap app is
taken over the first time. Code: `Sources/Outliner/MindMap/`; `scripts/test-mindmap.sh` drives real windows on a
throw-away outline.

## Search

The search field above the document tree (⇧⌘F) filters the tree as you type: documents whose title or text
contains all the words (case and accents ignored). Parent documents stay visible in grey. ↓ or Return jumps into the
results, Esc clears the search. Opening a result scrolls to and flashes the first match. Search combines with the
tag filter; moving documents is off while the tree is filtered.

## Tags

- Tag a document by typing `#tag` anywhere in it (`#work/client` for nested tags), or with **Add Tag…** (⇧⌘T, or
  the tag toolbar button), which puts the tag on a tag line below the title. **Remove Tag…** removes one.
  `#` inside words (C#), numbers (#12), code and links are not tags. Tags are not case-sensitive.
- The **Tags** list below the document tree shows every tag with its document count. Select one or more tags (⌘-click)
  to show only documents that have all of them; their parent documents stay visible in grey for context.
  Esc in the tag list (or the ⓧ button) shows all documents again. Filtering by `work` includes `#work/client`.
- While a tag filter is on, moving documents is disabled; new documents get the selected tags.
- Right-click a tag to **rename** or **delete** it in every document.

## Copy, paste, mail

- **⌘C / ⌘V in the navigator** copy and paste documents (with their sub-documents and images). Paste puts the copy
  below the selection; **Paste as Child** (⌥⌘V) puts it inside. **Duplicate** is ⌘D. From anywhere: Outline ›
  Copy Document (⌃⌘C) / Paste Document (⌃⌘V).
- A copied document is on the clipboard as Markdown text, rich text/HTML and as the `.md` file, so it pastes into
  Mail, Pages, Notes, text editors or Finder. Sub-documents follow as deeper headings.
- Pasting plain text from another app creates a new document (first line = title); pasting `.md` files copied in
  Finder copies them in.
- **Send by Mail…** (⇧⌘M, or the envelope button) opens a new mail with the formatted document, its
  sub-documents and the images inline. **Send as Attachments…** attaches the `.md` and image files instead.
- **Share** (toolbar button, or Outline › Share) gives each target content that keeps the images:
  Mail – images inline · Messages – text plus the image files · AirDrop – a PDF of the document ·
  Notes – a new note in the default folder with the images in place (created through Notes scripting) ·
  Freeform, Reminders… – formatted text plus the image files · Save as PDF… · More… (share sheet with the PDF).

## Links

Click a link (`[text](url)` or a plain `https://…` / `www.…` address) to open it in the browser; relative paths
open files next to the document. On the cursor's line, where the Markdown is shown, a click edits — ⌘-click opens.

## Images

Drag images into a document (from Finder, Photos, a browser…), paste them (⌘V), or use Format › Insert Image… (⌥⌘I).
The image is inserted at the drop position or the cursor: Outliner asks for a name, saves the file next to the
document's `.md` file and inserts `![name](name.png)`. The image is shown below its line; the Markdown appears when
the cursor is on that line. Right-click an image line for **Rename Image…** (updates links in that folder's documents).
The name prompt can be turned off in Settings.

When a document moves to another level, its images move with it (images still used by other documents there are
copied). Deleting a document moves the images only it used to the Trash.

## Import Markdown files

File › Import Markdown Files… (⇧⌘O) imports `.md` files and folders — below the selected document, inside it, or
at the top level. You can also drag them from Finder into the document tree, right where they should go.
The originals are copied, not moved. A file starting with `# Heading` gets that heading as its title (and file
name); otherwise the file name becomes the title and is added as the first line. A folder becomes a document with
its files and sub-folders as children; a `Name.md` next to a `Name/` folder keeps its children. Linked images are
copied along, and files in other encodings are converted to UTF-8.

## Import from Apple Notes

File › Import from Apple Notes… (⇧⌘I, or the toolbar button) lists your Notes folders. Pick folders and a target
(top level or inside the selected document). Each folder becomes a document with its notes as child documents,
converted from Notes HTML to Markdown, with the notes' creation and modification dates. Embedded images are saved
next to the document (named after the Notes attachment or the note) and linked in place; other attachments are
not imported. Locked notes are skipped, and nothing in Notes is changed. The first import asks for permission to control Notes
(System Settings › Privacy & Security › Automation).

Settings (⌘,) chooses the root folder (default `~/Documents/Outliner`) and the design: **Classic** (standard macOS
look) or **Modern** (the icon's sky blue, navy and cream; blue gradient sidebar with raised selection pills, the
document on a rounded cream sheet with a shadow). The window switches immediately.
