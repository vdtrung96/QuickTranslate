# QuickTranslate

Select text in any Windows app, press **Ctrl+C twice**, and a translation pops up next to the mouse.

- Works anywhere you can copy text: Word, PDF readers, browsers, email.
- Any language → Vietnamese; text that is already Vietnamese → English.
- Two engines in one popup: **Google Translate** (online, instant) and **TranslateGemma** running on your own PC through [Ollama](https://ollama.com) (works offline, follows your glossary).
- Tidies text copied from PDFs (re-joins hard-wrapped lines and hyphenated words).
- One small AutoHotkey v2 script, no API key.

## Install

**With AutoHotkey installed**

1. Install [AutoHotkey v2](https://www.autohotkey.com/).
2. Download `QuickTranslate.ahk` and `glossary.txt` into one folder and double-click `QuickTranslate.ahk`.

**Portable (nothing to install)**

1. Download the AutoHotkey v2 zip from its [releases page](https://github.com/AutoHotkey/AutoHotkey/releases) and take `AutoHotkey64.exe`.
2. Put it next to `QuickTranslate.ahk` and rename it `QuickTranslate.exe`.
3. Double-click `QuickTranslate.exe`. AutoHotkey runs the `.ahk` file with the same name.

On first launch the script adds itself to Windows startup. To stop that, right-click the tray icon and untick **Start with Windows**.

**Offline engine (optional)**

1. Install [Ollama](https://ollama.com/download) (per-user, no admin rights needed).
2. In a terminal: `ollama pull translategemma:4b` (3.3 GB).

Without Ollama the popup simply shows Google's translation. The engine can be switched off from the tray menu.

## Use

| Action | Result |
| --- | --- |
| Select text, press Ctrl+C twice | Popup: Google first, TranslateGemma added below when ready |
| Click a translation | Copy it |
| Esc, or click elsewhere | Close the popup |

A single Ctrl+C still copies as usual. With no internet, only TranslateGemma is shown.

## Glossary

`glossary.txt` holds your preferred terms, one per line (`English term = thuật ngữ tiếng Việt`); open it from the tray menu with **Edit glossary**. It works in both directions, and longer entries win (`triboelectric nanogenerator` before `nanogenerator`).

Before TranslateGemma runs, your wording is written into the selection. If the model still rewords a term, QuickTranslate translates once more with placeholders that the model copies through, then puts your wording back. Placeholders alone keep terms reliably but garble word order when two terms sit next to each other ("piezoresistive fiber"), so they are only the fallback. In a test on 11 sensor and fiber sentences (9 English, 2 Vietnamese), every glossary term came out as written: 8 sentences needed one pass, 3 needed the second.

Keep the glossary to distinctive technical terms. In tests, everyday words such as `fiber = sợi` made the translations worse.

Example: *"The piezoresistive sensor exhibits a gauge factor of 25."* Google gave "Cảm biến **áp điện**…" (piezoelectric, wrong); TranslateGemma with the glossary gave "Cảm biến **áp trở**…".

## Settings

Edit the block at the top of `QuickTranslate.ahk`, then reload the script from the tray menu:

| Setting | Default | Meaning |
| --- | --- | --- |
| `TARGET_LANG` | `vi` | Language to translate into |
| `REVERSE_LANG` | `en` | Used when the selection is already in `TARGET_LANG` (`""` turns this off) |
| `DOUBLE_MS` | `400` | Maximum gap between the two Ctrl+C presses (ms) |
| `POPUP_W`, `FONT_NAME`, `FONT_SIZE` | `520`, Segoe UI, `11` | Popup width and font |
| `TIMEOUT_S` | `6` | Google: give up after this many seconds |
| `LOCAL_MODEL` | `translategemma:4b` | Ollama model (`translategemma:12b` is better but needs more RAM) |
| `LOCAL_KEEP` | `10m` | How long the model stays in memory after the last use |
| `LOCAL_PRELOAD` | `false` | `true`: start loading the model at the first Ctrl+C |
| `LOCAL_MAX` | `1500` | TranslateGemma translates at most this many characters |

## Speed

- Google: about 0.3–1.5 s per sentence. The first Ctrl+C already copies the selection, one HTTPS connection stays open, and repeated text comes from a cache.
- TranslateGemma 4B on a laptop CPU without a GPU (Core i5-8350U, 8 GB RAM): about 5–15 s per sentence once loaded, twice that when a term needs the second pass. Loading takes 15 s or more, and the model is unloaded after 10 minutes of inactivity. Google's result is shown meanwhile. A GPU makes it much faster.

## Notes

- Google's free web endpoint (`translate.googleapis.com`) is unofficial: Google may rate-limit very heavy use or change it.
- The second Ctrl+C is not passed on to the app, so Office's "Ctrl+C twice" clipboard pane does not open.
- Scanned PDFs contain images, not text, so there is nothing to copy.
- Windows only.
