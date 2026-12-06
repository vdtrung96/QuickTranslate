# QuickTranslate

Select text in any Windows app, press **Ctrl+C twice**, and a translation pops up next to the mouse.

- Works anywhere you can copy text: Word, PDF readers, browsers, email.
- Any language → Vietnamese; text that is already Vietnamese → English.
- Tidies text copied from PDFs (re-joins hard-wrapped lines and hyphenated words).
- Google Translate, no API key. One small AutoHotkey v2 script.

## Install

**With AutoHotkey installed**

1. Install [AutoHotkey v2](https://www.autohotkey.com/).
2. Download `QuickTranslate.ahk` and double-click it.

**Portable (nothing to install)**

1. Download the AutoHotkey v2 zip from its [releases page](https://github.com/AutoHotkey/AutoHotkey/releases) and take `AutoHotkey64.exe`.
2. Put it next to `QuickTranslate.ahk` and rename it `QuickTranslate.exe`.
3. Double-click `QuickTranslate.exe`. AutoHotkey runs the `.ahk` file with the same name.

On first launch the script adds itself to Windows startup. To stop that, right-click the tray icon and untick **Start with Windows**.

## Use

| Action | Result |
| --- | --- |
| Select text, press Ctrl+C twice | Translation popup |
| Click the popup | Copy the translation |
| Esc, or click elsewhere | Close the popup |

A single Ctrl+C still copies as usual.

## Settings

Edit the block at the top of `QuickTranslate.ahk`, then reload the script from the tray menu:

| Setting | Default | Meaning |
| --- | --- | --- |
| `TARGET_LANG` | `vi` | Language to translate into |
| `REVERSE_LANG` | `en` | Used when the selection is already in `TARGET_LANG` (`""` turns this off) |
| `DOUBLE_MS` | `400` | Maximum gap between the two Ctrl+C presses (ms) |
| `POPUP_W`, `FONT_NAME`, `FONT_SIZE` | `520`, Segoe UI, `11` | Popup width and font |
| `TIMEOUT_S` | `6` | Give up after this many seconds |

## Why it is fast

- The first Ctrl+C already copies the selection, so nothing waits for another copy.
- One HTTPS connection to Google stays open. After a pause, the first Ctrl+C reopens it in the background while you press the second.
- Text translated before comes from a cache instantly.
- The second Ctrl+C is not passed on to the app, so Office's "Ctrl+C twice" clipboard pane does not open.

A new sentence typically takes 0.3–0.6 s, most of it Google's processing time.

## Notes

- Uses Google Translate's free web endpoint (`translate.googleapis.com`). It is unofficial: Google may rate-limit very heavy use or change it.
- Scanned PDFs contain images, not text, so there is nothing to copy.
- Windows only.
