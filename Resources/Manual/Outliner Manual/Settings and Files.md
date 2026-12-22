# Settings and Files

## Settings

**Outliner › Settings…** (**⌘,**):

- **Root folder** — the folder that holds your outline. The first time, Outliner uses `Documents/Outliner` in your home folder. Choose another folder (for example one in iCloud Drive or Dropbox) with **Choose…**.
- **Ask for a name when adding an image** — turn the image name question on or off.
- **Design** — **Classic** looks like a standard Mac app. **Modern** uses the colours of the Outliner icon: a blue sidebar with raised, rounded highlights and the document on a cream sheet, so Outliner is easy to tell apart from other apps. The window changes at once.

## How your documents are stored

Everything is plain files you can open with any other app:

| In the outline | On disk |
| --- | --- |
| Document “Projects” | `Projects.md` |
| Its children | the folder `Projects/` next to it |
| Images of a document | image files next to its `.md` file |
| Order of documents | a hidden file `.outliner.json` in each folder |

- **File › Reveal in Finder** (**⇧⌘R**) shows the selected document in Finder.
- If you rename a document or its folder in Finder, Outliner renames the other one and updates the title.
- Changes made by other apps appear in Outliner automatically.

## Backups

Because everything is files, Time Machine and cloud folders back up your outline like any other documents.
