# DocReader

An offline document reader for Android, built with Flutter. Open PDF,
Word, PowerPoint, Excel and text documents entirely on the phone — no
internet, no account, no ads.

## What it opens

| Format | Extensions | Rendering |
| --- | --- | --- |
| PDF | `.pdf` | Full fidelity (PDFium) |
| Word | `.docx`, `.docm` | High fidelity (bundled docx-preview engine) |
| PowerPoint | `.pptx`, `.pptm` | High fidelity (bundled PPTXjs engine) |
| Excel | `.xlsx`, `.xlsm` | High fidelity (bundled SheetJS + style layer) |
| Excel (legacy) | `.xls` | Values, no styling |
| CSV / TSV | `.csv`, `.tsv` | Full |
| Rich text | `.rtf` | Text and basic formatting |
| Word / PowerPoint (legacy) | `.doc`, `.ppt` | Text only, labelled in the app |
| Plain text | `.txt`, `.md`, `.log`, `.json` | Built-in reader with search + text size |

Password-protected documents are detected and reported, but cannot be
opened yet. Very complex Office layouts (unusual fonts, animations,
charts, pivot tables) may differ from Microsoft Office.

## Features

- Open documents with the system file picker (multiple files at once),
  or straight from WhatsApp, Gmail and file managers ("Open in
  DocReader" / share to DocReader)
- Imported documents are copied into the app's private library, so
  recents keep working offline after the original app's temporary
  permission expires
- Recents, favourites, library search and format filters
- In-document search with hit count
- Page / slide / sheet navigation, go-to-page, and document outline
  (headings, slide titles, sheet names)
- Continue reading: reopens at the page where you stopped
- Share documents back out through the Android share sheet
- Light / dark / system theme
- Four bundled sample documents (PDF, Word, PowerPoint, Excel)
- **No INTERNET permission** in the release build — Android itself
  prevents the app from going online

## How it works

- `lib/main.dart` — the whole Flutter app: library, viewer chrome,
  text reader, and state (persisted as JSON through a native channel,
  so no storage plugin is needed)
- `android/.../MainActivity.kt` — system file picker
  (`ACTION_OPEN_DOCUMENT`, no storage permission), VIEW/SEND intent
  handling, copying files into private storage, sharing via
  `FileProvider`, and key/value persistence
- [`offline_document_viewer`](https://pub.dev/packages/offline_document_viewer)
  — bundled on-device rendering engines (PDFium, docx-preview, PPTXjs,
  SheetJS) with metric-compatible fonts; documents cannot reach the
  network from inside the viewer

## Build and run

See [SETUP.md](SETUP.md). Short version:

From the project zip:

```powershell
flutter pub get
flutter run
```

From a Git clone, first regenerate the binary files that are not kept
in the repository (Gradle wrapper jar and launcher PNGs) — this does
not overwrite the app code or Gradle configuration:

```powershell
flutter create --platforms=android --org com.khalid --project-name doc_reader .
flutter pub get
flutter run
```

## Roadmap

- Open password-protected PDFs
- PDF bookmarks and thumbnails
- Annotations (highlight, notes) and signing
- Convert Office documents to PDF
- OpenDocument formats (`.odt`, `.ods`, `.odp`) and EPUB
