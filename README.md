<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/harf-lockup-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/brand/harf-lockup-light.svg">
    <img src="docs/brand/harf-lockup-light.svg" alt="Harf" width="360">
  </picture>
</p>

# Harf

Harf (حرف, "letter") fixes text typed with the wrong keyboard layout on macOS.
Type Arabic while the US layout is active and you get `hgsghl` instead of
`السلام`; Harf notices, replaces it with the right text and switches the layout
for you. English typed under the Arabic layout is fixed the same way. When the
layout was right and an English word is simply misspelt, Harf offers a
correction on a card and never applies it unasked. It runs as a menu-bar agent
with no Dock icon and keeps what it observes on the machine. It makes
no network request unless you explicitly ask it to check for a new version.

Version 1.1.0, macOS 14 or newer.

## Install

With Homebrew:

    brew tap alialhawas/harf
    brew install --cask alialhawas/harf/harf

Or download the disk image from the
[Releases page](https://github.com/alialhawas/Harf/releases) and drag Harf to
Applications.

The build is signed but not notarised, so macOS refuses to open it the first
time. Open **System Settings → Privacy & Security**, find the message naming
Harf and press **Open Anyway**. You only do this once.

On first launch, grant the two permissions Harf asks for: **Accessibility** and
**Input Monitoring**. To start it at login, use Settings → General →
**Start Harf at login**.

## Updating

    brew upgrade --cask alialhawas/harf/harf

`harf --update` checks for a newer release and, for a Homebrew install, runs
that upgrade for you. `harf --update --check-only` only reports. The menu has a
**Check for Updates…** item that does the same check. Harf does not download or
replace itself, and it never checks on its own.

## Using it

| | |
| --- | --- |
| Automatic fix | Type normally. About a third of a second after you stop at the end of a finished word, or a second after you stop anywhere else, wrong-layout text is replaced and the layout switches. |
| How it is written | As one replacement where the app allows it; otherwise by backspacing and retyping. |
| Suggestion card | Borderline cases appear as a card next to the caret. **Tab** accepts, **Esc** dismisses. |
| Spelling | A misspelt English word gets a card only. It is never fixed automatically. |
| ⌃⌘F | Flip the selection (or the last thing you typed) to the other layout. |
| ⌘⌥Z | Undo the last fix, for 30 seconds. |
| ⌘⌥P | Pause or resume. |
| Per-app mode | `normal`, `suggestOnly` (cards only) or `off`. Terminals start as `suggestOnly`, password managers as `off`. Set it from the menu, Settings → Applications, or `harf --policy`. |

Details: [docs/usage.md](docs/usage.md).

## Settings and command line

The Homebrew cask puts `harf` on your PATH. A change made with it reaches the
running app without a restart.

| Setting | Values | Default |
| --- | --- | --- |
| `paused` | `yes` / `no` | `no` |
| `sensitivity` | `conservative` / `balanced` / `eager` | `balanced` |
| `confident` | a score, `70` or `0.70`, or `off` | `80` |
| `buffer` | 20–500 keystrokes | `200` |
| `idle` | seconds before the buffer is dropped | `10` |
| `learn` | `yes` / `no` | `yes` |
| `spelling` | `yes` / `no` | `yes` |
| `fastBoundary` | `yes` / `no` | `yes` |
| `wholeSwap` | `yes` / `no` | `yes` |
| `debugLogging` | `yes` / `no` | `no` |
| `defaultPolicy` | `normal` / `suggestOnly` / `off` | `normal` |

```
harf --status                         every setting, permission and list
harf --set sensitivity eager          change a setting
harf --policy <bundle-id> <mode>      set an app to normal, suggestOnly or off
harf --words list                     words Harf has learned
harf --latency                        how long recent corrections took
harf --decide "hgsghl ugd;l"          why it would or would not act
harf --quit                           stop the running app
harf --help                           every command and setting
```

`harf` on its own does not start the app; open `/Applications/Harf.app` for
that. Full reference: [docs/command-line.md](docs/command-line.md).

## Privacy and safety

- Keystrokes are held in memory only: 200 keys at most, dropped after 10
  seconds of silence. Both limits are adjustable (`buffer`, `idle`).
- Password fields and secure input are never captured.
- The only file Harf writes is its list of learned words,
  `~/Library/Application Support/Harf/lexicon.json`. `harf --set learn off`
  stops learning and erases the file.
- Before deleting anything, Harf reads the text in front of the caret through
  the accessibility API and checks it matches what you typed. If it cannot, the
  fix is only offered as a suggestion.
- The update check is the only network use, and only when you ask for it. It
  sends no keystrokes, no identifier and no telemetry.

## Troubleshooting

- **Stuck on "Needs … permission"**: the grant belongs to an older build.
  Remove the stale Harf entries from both System Settings panes and grant them
  again.
- **Nothing is being fixed**: check the status line says `Active (capturing)`,
  the app is not set to `off` or `suggestOnly`, and both an English and an
  Arabic input source are enabled.
- **A fix went wrong**: press ⌘⌥Z within 30 seconds.

More in [docs/troubleshooting.md](docs/troubleshooting.md).

### The debug window

Menu → **Debug Window** shows what Harf currently holds and why it last acted.
It is the one place typed text is displayed, so its contents are sensitive. It
holds nothing while it is closed.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/debug-window-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/debug-window-light.png">
  <img src="docs/debug-window-light.png" alt="The Harf Debug window just after hgsghl ugd;l was typed in TextEdit and fixed: an empty buffer, the last decision with verdict autoApply, scores 0.13 / 0.90, delete 12, insert السلام عليكم, result applied, and the twelve keystrokes in the event table." width="560">
</picture>

Here `hgsghl ugd;l` was typed in TextEdit and fixed. **Buffer** is empty again:
0 keys, last reset `manual` (Harf clears it once a fix is written), frontmost
app `com.apple.TextEdit`. **Decisions** shows the evaluation of the region
`hgsghl ugd;l`: verdict `autoApply`; `cur / alt` 0.13 / 0.90, the scores of the
keys read through the current layout and through the other one; no guards
fired; policy `normal`; 45.6 ms to decide. It deleted 12 characters, inserted
`السلام عليكم`, and the result was `applied`. The table lists the last keys,
newest first: key code, modifiers, the text each produced, what the buffer did
with it (`append`), and its age when the window last updated.

## How it works

<p align="center">
  <img src="docs/how-it-works.svg" alt="Keystrokes are captured as keycodes, buffered, and on a pause rendered through both keyboard layouts. Both readings are scored offline; a decisively better reading passes the safety gates and is rewritten in place, a borderline one is offered as a suggestion, and anything else is left alone." width="100%">
</p>

Harf records the physical keys you pressed, not the characters on screen. When
you pause, it renders those keys through both layouts and scores each reading
against an offline language model. A clear winner is rewritten in place, a
close one is offered as a card, and anything else is left alone. Details:
[docs/how-it-works.md](docs/how-it-works.md).

## Building from source

Requires Swift 5.9 or newer from the Xcode Command Line Tools.

    scripts/make-cert.sh    # once: a stable signing identity, so the
                            # permission grants survive rebuilds
    make install            # build, sign, install to /Applications, launch
    make test               # run the test suite

Run `scripts/make-cert.sh` before `make install`, or macOS drops both grants on
every rebuild. See [docs/building-and-releasing.md](docs/building-and-releasing.md).

## Uninstall

    brew uninstall --zap --cask alialhawas/harf/harf

For a copy installed from a checkout, run `scripts/uninstall.sh`.

## More

- [Using Harf](docs/usage.md): every feature, the menu, Settings, memory and vocabulary
- [Command line](docs/command-line.md): every command, updates, inspecting a decision
- [Troubleshooting](docs/troubleshooting.md)
- [How Harf works](docs/how-it-works.md): why it exists, the pipeline, language models
- [Building and releasing](docs/building-and-releasing.md): install details, signing, notarisation, removal
- [Manual verification checklist](docs/manual-checklist.md)
