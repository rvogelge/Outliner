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
| ⌘B ⌘I ⇧⌘X ⇧⌘C ⌘K | bold, italic, strikethrough, code, link |
| ⌘0 ⌘1 ⌘2 ⌘3 | body text, headings |
| ⇧⌘8 ⇧⌘7 ⇧⌘9 ⌘' ⌥⌘C | bullets, numbers, tasks, quote, code block |
| Tab / ⇧Tab in a list | indent / outdent |

Markdown markup is hidden except on the line with the caret. Hover a formatted word to see it with its Markdown markup.

The toolbar has buttons for new document, new child, delete, move up/down/out/in and Show in Finder.

Settings (⌘,) chooses the root folder (default `~/Documents/Outliner`).
