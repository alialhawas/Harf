# How Harf works

## Why this exists

If you write in two languages all day, you do not think about the keyboard
layout — you think about the sentence. So you switch to English to paste a link
or answer a colleague, then come back to write in Arabic and start typing
without switching back. Nothing warns you. The first sign that anything is wrong
is a line of nonsense on the screen:

    hgsghl ugdj      instead of   السلام عليك
    اخص ه يهي صاشف    instead of   how i did what

The text is not lost, it is simply being drawn through the wrong table: every
key you pressed was the right key. But there is no way to tell macOS that, so
the ritual is always the same — select the line, delete it, find the layout
switcher, and type the whole thing again. A dozen times a day, that is real time
and real irritation, and it interrupts the thing you were actually thinking
about.

Harf removes the ritual. It notices the moment you pause, works out that what
you typed is only meaningful under the other layout, and rewrites it in place —
switching the keyboard for you, so the next word you type is already in the
language you meant. You keep writing. In practice you stop noticing that you
ever forgot.

The reverse direction is handled the same way: English typed while Arabic is
active comes out as `اخص ه`, and gets turned back into `how i`.

## How it works

<p align="center">
  <img src="how-it-works.svg" alt="Keystrokes are captured as keycodes, buffered, and on a pause rendered through both keyboard layouts. Both readings are scored offline; a decisively better reading passes the safety gates and is rewritten in place, a borderline one is offered as a suggestion, and anything else is left alone." width="100%">
</p>

The diagram is also available as an [editable Excalidraw
canvas](dodoma-how-it-works.excalidraw) — drag it onto
[excalidraw.com](https://excalidraw.com) to rearrange it.

Three illustrated walkthroughs live in `docs/`. Each opens straight from the
browser — no checkout required:

| | What it is | Open it |
|---|---|---|
| **Slide deck** | 13 slides covering the whole pipeline, the safety gates, and the two bugs that only live use found. Arrow keys or space to advance. | [view](https://htmlpreview.github.io/?https://raw.githubusercontent.com/alialhawas/Harf/main/docs/how-it-works.html) · [source](how-it-works.html) |
| **Diagram** | The flow above as an editable canvas — every box and arrow can be moved. | [open in Excalidraw](https://excalidraw.com/#url=https://raw.githubusercontent.com/alialhawas/Harf/main/docs/dodoma-how-it-works.excalidraw) · [SVG](how-it-works.svg) |
| **Capture &amp; segmentation** | 10 slides answering one question in detail: is text judged word by word or a line at a time, and how are the words captured in the first place. | [view](https://htmlpreview.github.io/?https://raw.githubusercontent.com/alialhawas/Harf/main/docs/how-capture-works.html) · [source](how-capture-works.html) |

GitHub serves `.html` as plain text rather than rendering it, which is why the
deck link goes through `htmlpreview` — it fetches the raw file and renders it in
place. Nothing is uploaded anywhere.

The [Harf origin story](why-we-built-harf.html) covers the Arabic/English
workflow that inspired the app, interactive system diagrams, and setup. Readers
can switch the complete article between English and Arabic. It uses Hatif
branding with PlanetScale-style illustrations. Open the HTML file from a
checkout; keep the adjacent `docs/assets/` directory for its logo, fonts, and SVG.

Harf does not read the characters on your screen and guess. It records the
**key codes** you pressed — physical positions on the keyboard, which are the
same whatever layout is active — and when you pause, a third of a second after
a finished word or a second otherwise, it renders that key sequence twice: once through the layout you actually had selected, and
once through the other one. Both renderings are real text produced by macOS's
own `uchr` tables, not a character substitution table, so shifted keys, Caps
Lock and the Arabic layout's `لا` ligature all come out right.

The two renderings are then scored against an offline language model per
language: a letter-bigram probability and a dictionary-coverage fraction over a
list of up to 40,000 words, combined into one number. If the alternate layout scores far
better than what is on screen, and none of the guards fire — too short, mostly
digits, an email address or a path, a word that is legitimate in both languages
— Harf acts. How much better "far better" has to be is the **aggressiveness**
setting. A clear win is rewritten silently; a narrower one is offered as a
suggestion card next to the caret; anything else is ignored and forgotten.

Only when the layout check found nothing does Harf look at spelling, and only at
the last English word you finished with a space. If it is at least four letters,
plain lower case (or capitalised at the start of a sentence), unknown to the word
list and to your own vocabulary, and the macOS spell checker — on the machine,
asked in English explicitly — has a guess one edit away that the word list does
know, the guess is offered on the same card. A spelling card is never applied
without you, never switches the layout, and ⌘⌥Z takes an accepted one back. A
word that was offered a correction is not counted toward your vocabulary.

## Language models

Detection is fully offline. `Sources/DodomaCore/Resources` holds a word list of
up to 40k words and a letter-bigram table per language, generated by `Tools/build-ngrams.py`
from the MIT-licensed
[FrequencyWords](https://github.com/hermitdave/FrequencyWords) corpus, merged
with a small hand-curated Gulf Arabic supplement (`Tools/dialect/ar.txt`, which
is tracked, so a fresh clone regenerates the same models). Both downloads are
pinned to a commit and their sha256 asserted before anything is cached.

That script is the only thing the **build** touches the network for, it only does
so on a developer machine when `Tools/data/` is cold, and its output is
committed. Detection never opens a socket: no part of watching, scoring or
correcting what you type involves the network at any setting. The one request
the app can make is the update check described under
[Checking for updates](command-line.md#checking-for-updates), and only when you ask for it. The
release plumbing has network of its own — `scripts/release.sh` uploads to GitHub,
notarises with Apple and pushes the tap, and `scripts/devid-setup.sh` talks to
your keychain and to Apple's certificate authority — but none of that is part of
a build or a run.

See `Sources/DodomaCore/Resources/LICENSES.md` for attribution.
