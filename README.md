# Outliner

A native macOS outliner. Every document is a Markdown file; the outline hierarchy is the folder structure.

## Build & run

```bash
./scripts/build-app.sh            # -> build/Outliner.app
./scripts/build-app.sh --install  # also copies it to ~/Applications
```

Needs only the Xcode Command Line Tools (Swift 5.10+), macOS 14+.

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
- Renaming in the navigator (click a selected row, or File › Rename) rewrites the title line.
- Renaming a `.md` file or a children folder in Finder renames its partner and the title line too.
- A folder without a matching `.md` shows as a folder node; its `.md` is created when you first type in it.
- The order of siblings is kept in a hidden `.outliner.json` per folder.
- Delete moves the file and its folder to the Trash.

## Keys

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
  Notes, Freeform, Reminders… – formatted text with embedded images · Save as PDF… · More… (share sheet with the PDF).

## Images

Drag images into a document (from Finder, Photos, a browser…), paste them (⌘V), or use Format › Insert Image… (⌥⌘I).
The image is inserted at the drop position or the cursor: Outliner asks for a name, saves the file next to the
document's `.md` file and inserts `![name](name.png)`. The image is shown below its line; the Markdown appears when
the cursor is on that line. Right-click an image line for **Rename Image…** (updates links in that folder's documents).
The name prompt can be turned off in Settings.

When a document moves to another level, its images move with it (images still used by other documents there are
copied). Deleting a document moves the images only it used to the Trash.

## Import from Apple Notes

File › Import from Apple Notes… (⇧⌘I, or the toolbar button) lists your Notes folders. Pick folders and a target
(top level or inside the selected document). Each folder becomes a document with its notes as child documents,
converted from Notes HTML to Markdown, with the notes' creation and modification dates. Locked notes are skipped,
images become `*[image]*`, and nothing in Notes is changed. The first import asks for permission to control Notes
(System Settings › Privacy & Security › Automation).

Settings (⌘,) chooses the root folder (default `~/Documents/Outliner`).
