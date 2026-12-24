# Using Harf

## Automatic fixing

Type normally. A third of a second after you stop at the end of a word — or a
second after you stop anywhere else — Harf evaluates what you typed; if it
acts, the text is replaced, the input source switches, the menu-bar item flashes
`⇄ ع/E` and the menu gains a `Last fix:` line naming what was replaced, what
replaced it, in which app and when.

## Correcting as soon as a word is finished

Once a space has finished a word, Harf corrects the run about a third of a
second after you stop typing — including a pause part-way into the next word.
The verdict is worked out while you type, so only that pause stands between
you and the edit. A first word you have not yet finished with a space is left
alone until the one-second evaluation. The quick pass only ever applies what
the one-second evaluation would have applied to the same text; cards,
spelling, learning and the second look stay with the one-second evaluation,
which still runs. Keys you type while a correction is being written are held
back and delivered right after it, in order, under the new layout — nothing is
lost.

```
harf --set fastBoundary off
```

switches this off: corrections then wait for a full one-second pause, and keys
typed during a correction reach the application as they always did — the
slower, more cautious behaviour.

## Replacing the whole word in one step

Where the application's text field allows it, a correction is written as one
accessibility replacement of the text behind the caret, instead of a run of
backspaces followed by the new text. This applies to automatic fixes,
accepted suggestions and ⌘⌥Z on them; a flip (⌃⌘F) is typed as always.

Before anything is touched, Harf checks that the focused field is the one it
just verified, is not a password field, has nothing selected, holds exactly
the text being replaced behind the caret, and lets both the selection and the
selected text be set. If any of that fails, the backspace correction runs
instead, and an app whose fields cannot do it at all is not asked again until
Harf restarts. Once the replacement is written it is read back; if the field
does not show it, Harf does not retry, fall back or try to repair it — it
drops what it was tracking, offers no undo for it, and never uses the
one-step replacement in that app again until Harf restarts. Terminals, and
apps set to `suggestOnly` or `off` or exempted from caret verification, are
corrected exactly as before.

An app's own ⌘Z after a one-step replacement may behave differently from after
a backspace correction — some undo it in one step, some not at all. Harf's
⌘⌥Z works the same either way.

```
harf --set wholeSwap off
```

switches this off: every correction is then erased letter by letter and
retyped, the slower, more conservative way.

## How long corrections take

`harf --latency` prints how long recent corrections took — per path and
trigger, from the last key to the edit, with percentiles for each stage, which
way each was written (`edit by wholeSwap` or `keystrokeBurst`) and how often
the one-step replacement stepped aside — from the running copy's memory.
Nothing is written to disk and no text is recorded.

## The suggestion card

Everything worth offering but not worth doing silently appears as a small
floating card next to the caret: borderline scores, applications set to *Suggest
only*, and automatic fixes downgraded because the caret could not be verified.
The card shows the proposed text and the text it would replace, struck through.

- **⇥** accepts, by exactly the same route as an automatic fix.
- **Clicking the card** does the same.
- **Esc**, typing anything else, clicking elsewhere, switching application, or
  four seconds of nothing all put it away. Tab and Esc are consumed only while a
  card is on screen; every other key goes through untouched.
- A card that was turned down is not offered again for the same text in the same
  application for a minute.
- The card never takes keyboard focus. The menu bar does not change and typing
  continues into whatever you were typing into.

It is positioned from the caret where the application reports one, and otherwise
from the focused control, the focused window, the pointer or the screen, in that
order. It works on a second display and shows over full-screen applications.

## Flip it yourself — ⌃⌘F

Some wrong-layout text is unreachable by any detector. `حق مرن` is what "pr lnk"
becomes on the Arabic layout, and both of those are real Arabic words, so there is
nothing to detect. For those, select the text and press **⌃⌘F**. The selection is
replaced by the same keystrokes rendered under the other layout — Arabic becomes
English, English becomes Arabic, decided by the script of what you selected rather
than by whichever layout happens to be active — and the input source switches to
match. Nothing is scored and nothing is deleted: typing over a selection replaces
it, so the flip is a single insertion.

- **With nothing selected**, the last run you typed is flipped instead, but only
  where Harf can read the text in front of the caret and confirm it matches what
  it recorded. In applications that expose no text — Ghostty, and web views such
  as Conductor — it refuses with a ✕. Select first there.
- **Where Accessibility is silent**, the selection is read by copying it: Harf
  presses ⌘C on your behalf, reads the pasteboard, and puts your clipboard back
  as it found it. Plain and rich text survive the round trip exactly; a copied
  file or image does not, so flip text, not files. Clipboard managers are told
  to ignore the write.
- **⌘⌥Z undoes a flip** for thirty seconds, the same as any other fix.
- **A card** then offers **Learn** / **Not**. Learn records the flipped words as
  yours in the language they are now in — including short ones like `pr` that
  counting can never reach — and stops counting the originals toward the other
  language. Not, or six seconds of nothing, leaves the dictionary alone. The flip
  stands either way.
- It is refused, with a ✕, while paused, in an application set to **Off**, while
  secure input is on, or in a password field — and in the last two cases before
  anything is copied. Applications set to *Suggest only* still flip: you asked.

Two costs to know about. ⌃⌘F is the default **Enter Full Screen** shortcut in Finder,
Safari, TextEdit and a number of other applications, and a global hotkey takes
precedence, so that toggle stops working while Harf runs. And a flip is slower than
it looks: it waits for you to let go of the chord, asks the application twice, and
may copy — expect a beat, not an instant.

## Undo — ⌘⌥Z

For **30 seconds** after a fix, ⌘⌥Z puts your original text back and switches
the layout back with it. The menu bar flashes ↩ and the `Last fix:` line gains
`(undone)`. The restored text is not re-fixed for a minute afterwards.

The offer is withdrawn by anything that means the correction is no longer the
last thing in front of the caret: pressing Return, clicking elsewhere, switching
application, switching the layout by hand, or the 30 seconds elapsing. If you
have typed more since the fix, ⌘⌥Z refuses with a ✕ rather than counting
backspaces over your new text. **Undo Last Fix** in the menu does the same
thing, and is greyed out whenever the shortcut would do nothing.

## Pause — ⌘⌥P

Stops all buffering and evaluation. The menu-bar item flashes ⏸ and ▶, the
status line reads `Paused`, and the menu item and the settings switch both
follow. The event tap keeps running so that unpausing needs no permission dance.

## The menu

| Item | |
| --- | --- |
| *Status line* | `Active (capturing)`, `Paused`, `Paused — secure input`, `Needs … permission`, or `Active (capturing) — degraded, click suggestions to accept` |
| *Last fix* | What was replaced, by what, where and when |
| **Undo Last Fix** ⌘⌥Z | Enabled only while there is something to undo |
| **Flip Selection** ⌃⌘F | Flip the selection, or the last run typed, to the other layout |
| **Pause Harf** | Same switch as ⌘⌥P |
| **Mode for &lt;app&gt;** | Normal / Suggest only / Off, for the application you were typing in |
| **Settings…** ⌘, | The window below |
| **Onboarding…** | Reopens the first-run walkthrough |
| **Check for Updates…** | Asks GitHub whether a newer release exists, on the click and never on a timer |
| **Open Accessibility / Input Monitoring Settings…** | The two System Settings panes |
| **Debug Window** | Live buffer, decisions and key log |
| **Quit Harf** | |

⌘⌥Z and ⌘⌥P are registered with Carbon and work from anywhere, whatever you are
typing in. The chords on **Settings…** and **Quit Harf** are ordinary menu key
equivalents, and Harf has no menu bar of its own — it is an accessory app — so
they only fire while one of its own windows is the key window. Use the menu.

## Making one app replace, and another only suggest

Every application is `normal` from the moment Harf is installed, including ones
you install next month. You never have to add an app to make Harf work in it —
you add one only to move it *away* from that default.

| Mode | What the app gets |
| --- | --- |
| `normal` | Rewrites silently when one reading wins clearly, and offers a card when the two are close |
| `suggestOnly` | Never deletes anything by itself. The card appears; **Tab** applies it, **esc** dismisses it, and so does carrying on typing |
| `off` | Nothing is captured at all in that application |

Three ways to set it, all writing the same value:

- **Menu bar** — put the application in front, click the Harf icon, use
  **Mode for &lt;app&gt;**. No identifier needed, and it names the app you were
  just typing in.
- **Settings → Applications** — **+ Add app…** picks one from `/Applications`;
  the popup on its row sets the mode.
- **Shell** — `harf --policy com.mitchellh.ghostty normal`.

To find an identifier for the shell form:

```
osascript -e 'id of app "Ghostty"'      # com.mitchellh.ghostty
harf --policy                           # every app already configured
```

Two things that are easy to get wrong. Removing a row does **not** switch Harf
off for that app; it deletes your override so the app follows the default
again. And `tmux` is not an application — it runs inside a terminal, so Harf
sees Ghostty or Terminal and never tmux. Set the terminal.

**`normal` is a ceiling, not a promise.** An application that exposes no
accessibility text cannot be rewritten silently whatever its mode says, because
Harf refuses to delete text it cannot verify first. Ghostty is the clear case:
it reports no focused element and no windows at all. There you get a card, and
**Tab** applies it. That is deliberate — a wrong rewrite in a shell is a mangled
command.

## Settings

**General** — aggressiveness, with a line explaining each level; spelling
suggestions, on by default; **Correct as soon as a word is finished** and
**Replace the whole word in one step**, both on by default (see above for what
turning each off does); the pause switch; start at login; and debug logging, which is the only switch that lets
typed text reach `os_log`, under the `decision` category. It is off by default,
and switching it off here also clears the `defaults write` override described
under [Troubleshooting](troubleshooting.md).

| Aggressiveness | |
| --- | --- |
| Conservative | Rewrites only on an overwhelming margin. Misses some real mistakes; almost never touches text it should not |
| Balanced | The default. Rewrites clear cases, offers the borderline ones |
| Eager | Rewrites on a smaller margin and offers more. More fixes and more wrong fixes; ⌘⌥Z is the way back |

**Applications** — the per-app policy table. `All other apps` is pinned at the
top and is the default every unlisted application follows. Each row can be
Normal, *Suggest only* or Off; **+ Add app…** adds one from `/Applications`, and
the **−** button removes the override so the app follows the default again.
Removing a row is not the same as switching Harf off for it.

A fresh install seeds two groups:

| Mode | Applications seeded on a fresh install |
| --- | --- |
| Suggest only | Terminal, iTerm2, Warp, Ghostty, kitty, Alacritty, WezTerm, Hyper |
| Off | 1Password 7 and 8, Bitwarden, Keychain Access, SecurityAgent, loginwindow |

Adding an application to the seed lists in a later release does not overwrite a
mode you have already chosen for it. Deleting a seeded row deletes the record of
your decision, so the seed returns on the next launch.

**Advanced** — the list of applications for which the verify-before-delete
accessibility read is skipped, the 30-second undo window (read-only) and the
three shortcuts — `⌥⌘Z` undo, `⌥⌘P` pause, `⌃⌘F` flip (read-only; rebinding is
not supported).

## Memory: how much is held, and for how long

Two numbers decide how much of your typing exists at any moment. They are the
tightest privacy control the app has, because everything else — the guards, the
policies, the secure-field checks — governs what Harf *does* with your
keystrokes, while these govern how many it has.

| | Default | Range | What it means |
| --- | --- | --- | --- |
| `buffer` | 200 keystrokes | 20–500 | How many keys are held at once. Older ones fall off the end |
| `idle` | 10 seconds | 2–120 | Silence after which the buffer is dropped entirely |

```
harf --set buffer 60      # hold about a short sentence
harf --set idle 5         # forget it after five seconds of not typing
```

Lowering either takes effect on what is **already** held, not only on what
arrives next. The trade is reach: a smaller buffer cannot correct a mistake that
began earlier in the line, because those keystrokes are gone. Nothing here is
ever written to disk — the buffer lives in memory and dies with the process, or
sooner, at any of the thirteen resets.

## Vocabulary: what `learn` does

The bundled word lists come from film subtitles. That is the right corpus for
prose and the wrong one for the way anyone actually works: `pr`, `dto`, `async`
and `endpoint` all score zero against them. Every unrecognised word drags a
reading down, so the words you type most are the ones Harf is least sure about.

So it watches what you write — but only for words the shipped list **does not
already have**. Ordinary words are never recorded: learning `the` or `create`
would change no score, and the counts would amount to a frequency profile of
your writing sitting on disk. What accumulates is the gap between the two
lists, and after **ten sightings** a word in that gap counts as real.

```
harf --words list                  # what is known, and what is on the way
harf --words add kubectl --lang en # skip the counting
harf --words remove kubectl --lang en
harf --words clear                 # erase everything, on disk as well
harf --set learn off               # stop learning and delete the file
```

`--words list` shows three things: words that crossed the line, words you added
by hand, and words part-way there with their count, so the rule can be watched
rather than taken on faith.

    en  1 known, 1 added by hand, 1 on the way
        backoffice   added
        kubectl      seen 11×
        endpoint     4/10

The file is rewritten at most every twenty seconds while the app runs, so what
you read is current without having to quit it. Edits go the other way just as
promptly: `add`, `remove` and `clear` write the file and then tell the running
copy, which merges the change into the vocabulary it is using rather than
replacing it — so a word added here counts on your next keystroke, the words
learned earlier in the session survive, and nothing has to be quit first.

What can be learned is deliberately narrow:

- **Only from text Harf examined and left alone.** It rendered your keys under
  both layouts, scored them, and concluded the text already reads as the
  language it is in. A run that produced a candidate teaches nothing, however it
  was resolved — so wrong-layout text cannot promote itself into the dictionary.
- **Not a word offered a spelling correction.** Ten typos of the same word
  would otherwise teach the typo, and it would never be flagged again.
- **Nothing under three letters**, which is noise rather than vocabulary.
- **Each language separately.** A word learned while writing English is never
  credited to Arabic.

This is the only thing Harf writes to disk:
`~/Library/Application Support/Harf/lexicon.json`, owner-readable only (0600).
It holds words you typed and how often, so it is worth knowing it exists: a
project codename or a client's name typed often enough will end up in it.
`--set learn off` stops the whole mechanism and erases the file.

Preferences live in one JSON blob under the `settings` key in `com.ali.dodoma`:

```
defaults read com.ali.dodoma settings   # or: harf --config
```

## What it holds, and where

Harf sees every keystroke you type. That is what it is for, and it is also the
reason to be exact about what it keeps.

| | |
|---|---|
| Keystrokes | in memory only, `--set buffer N` keys at a time, dropped after `--set idle N` seconds of silence |
| Password fields | never captured; detecting one purges the keystroke history immediately |
| Learned words | the only thing written to disk. `~/Library/Application Support/Harf/lexicon.json`, owner-readable (0600). `--set learn off` stops it and erases the file; `--words clear` erases it on demand |
| Everything else | nothing. The one request the app can make is an update check, and only when you ask for one — see [Checking for updates](command-line.md#checking-for-updates). It sends no keystrokes, no identifier and no telemetry; it reads the newest release tag and nothing else |

`--set debugLogging on` records the text of detected regions to the system log
for troubleshooting. It is off by default, and the text is written as private,
so it is redacted unless you deliberately widen the log. Turn it off when you
are done.

## Safety

Harf presses Delete in applications it does not own. Five independent things
stop it from doing that to text it should not:

- **Secure input.** `IsSecureEventInputEnabled()` is polled every second, re-read
  on every application switch, and read again at the moment of evaluation. While
  it is on — login window, `sudo`, most password fields — the buffer is dropped
  and the menu reads `Paused — secure input`.
- **Secure fields.** Before anything is shown or applied, the focused element is
  checked for the accessibility secure-text-field subrole. A password field
  drops the buffer, and nothing about it is published to the debug window or the
  log.
- **Terminals suggest only.** A wrong-layout rewrite in a shell is a command
  being retyped behind your back, and a mis-sized backspace burst there can send
  a half-deleted command to a running process.
- **Verify before delete.** Before the first backspace, Harf reads the text in
  front of the caret over the accessibility API and checks that it is exactly
  what it recorded you typing. If it does not match, or the application will not
  report its caret, the automatic fix is downgraded to a suggestion. The
  frontmost application is re-checked before every single event in the burst, so
  switching away mid-fix stops it within a couple of keystrokes.
- **Undo.** ⌘⌥Z, above, for the fixes that were wrong anyway.

Plus the two switches you control: **Pause**, and **Off** for an application.
