# Command line

The same binary is the menu-bar app and the command line, so there is no second
executable to install. The Homebrew cask puts it on your PATH as `harf`; from a
checkout, `swift run Harf <args>` is the same thing. A change made here reaches
the running copy without a restart: the setting is saved and that copy is then
asked to re-read it. If it cannot be asked, the command says so on standard
error — the setting is saved either way and is in force at the next launch.

## Starting and stopping

Open `/Applications/Harf.app` to start it. **`harf` on its own does not start the
app**: it prints a short usage block and exits `2`.

That is deliberate, and it is worth saying why, because the alternative looks
tidier and is not. The binary on your PATH is the app's own executable, so
typing `harf` used to start a complete menu-bar app — event tap included — out
of a terminal window that then had to stay open. Nothing announced it: Harf is
an accessory with no Dock tile, and a process started from the executable rather
than the bundle carries no bundle identifier, so it is invisible to
LaunchServices and to `pkill -x Harf` alike. The copy you later opened from
`/Applications` corrected everything you typed a second time.

```
harf --quit        stop the copy that is running
```

`--quit` asks the running copy through the same channel that enforces the
single-copy rule, so it works whichever way that copy was started, and the copy
goes out through its normal shutdown — which is what writes the words it has
learned in the last few seconds. `pkill` skips that, and is only worth reaching
for against a build older than this feature.

**Only one copy runs at a time.** A second one refuses to start, says which copy
won and how to stop it, and exits `3`. The check is a name registered in the
login session, not a search of what is running, so it catches a copy started
from a shell just as well as one started from a bundle — and it goes away by
itself when that copy does, with no lock file to clear after a crash.

Two escape hatches, both for development:

| Variable | Effect |
| --- | --- |
| `HARF_FORCE_APP=1` | start an unbundled build as the application: `swift run Harf`, `.build/release/Harf`, a debugger session |
| `HARF_IGNORE_INSTANCE=1` | skip the single-copy check, with a warning in the log — for the case where the name cannot be registered for some reason other than a second copy |

## Reading what is set

`harf --status` prints every setting, permission and list in full:

```
Harf 1.1.0

  running          yes (process 4321)
  accessibility    yes
  input monitoring yes
  state            Active (capturing)

  launch at login  yes
  shortcuts        ⌥⌘Z undo, ⌥⌘P pause, ⌃⌘F flip

  paused           no
  sensitivity      balanced
  confident score  80%
  buffer           200 keystrokes
  idle             10s, then the buffer is dropped
  learning words   yes
  spelling         yes
  fast correction  yes
  one-step replace yes
  debug logging    no

  default policy   normal   (every app not listed below)
  per-app modes    14
      com.apple.Terminal              suggestOnly
      com.mitchellh.ghostty           normal
      com.1password.1password         off
      …

  skipping verify  none

  words learned    8  (0 added by hand, 394 on the way)
  vocabulary file  /Users/you/Library/Application Support/Harf/lexicon.json
```

Every line above is the *running copy's* answer, not the terminal's. That
distinction is the whole reason the command asks it: macOS grants Accessibility
and Input Monitoring per process, so a terminal that has been granted
Accessibility — which any terminal running a build script has — used to make
`--status` print `accessibility yes` while the app itself was logging
`accessibility=false`, and the `state` line is the same sentence the menu bar
shows, taken from the same renderer. The settings are the ones that copy has
*applied*, and when they differ from what is saved the command says so.

With nothing running, or with a copy whose main run loop is busy enough not to
answer within two seconds, the grants read `unknown` rather than `no` — a
question that could not be asked has no answer, and `no` would send you to
System Settings to re-grant something that was never revoked. The settings shown
are then the saved ones, marked as such.

`harf --help` lists every command, every setting you can change, the values each
one accepts and its default. `harf --config` prints the settings as JSON, for
scripting and for `diff`.

## Changing it

```
harf --set paused yes              stop everything, without quitting
harf --set sensitivity eager       act on weaker evidence
harf --set confident 70            fix short words scoring 70% or better
harf --set buffer 60               hold fewer keystrokes in memory
harf --set idle 5                  drop them after 5s of silence
harf --set learn off               stop learning words, erase the file
harf --set spelling off            stop offering spelling corrections
harf --set fastBoundary off        wait for a one-second pause before
                                   correcting, the more cautious timing
harf --set wholeSwap off           always erase and retype a word rather than
                                   replace it in one step
harf --set defaultPolicy off       an allowlist: silent everywhere except the
                                   apps you then set to normal
harf --policy com.apple.Terminal off
harf --words add kubectl --lang en
```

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

`sensitivity` moves the three automatic gates together. `confident` is a
separate shortcut for text too short for those gates: a reading at or above it
is applied however few letters there are, and `off` restores the length rules.
They move independently, so turning `sensitivity` up while `confident` sits near
100 pulls in opposite directions.

## Checking for updates

This is the only thing in Harf that uses the network, and it happens when you
ask for it: the **Check for Updates…** menu item, or

```
harf --update                  check, then upgrade a Homebrew install
harf --update --check-only     check and report, change nothing
```

There is no timer, no check at launch and no setting that turns one on. Nothing
is asked of GitHub unless one of those two things is what you just did.

The request is a single unauthenticated `GET` of
`api.github.com/repos/alialhawas/Harf/releases/latest`, with a ten-second
timeout. It reads the newest release's tag and compares it against this build's
version, numerically and component by component, so `1.0.10` is correctly newer
than `1.0.9`. It sends no keystrokes, no identifier and no telemetry, and there
is nothing to opt out of because nothing happens on its own.

What it does next depends on how this copy was installed, which Harf works out
by checking whether `$(brew --prefix)/bin/harf` is a symlink into the bundle
that is running:

* **Installed with Homebrew** — `--update` runs
  `brew upgrade --cask alialhawas/harf/harf` and streams its output, exiting with
  Homebrew's own status. The menu offers the command with a button that copies
  it.
* **Anything else** — the release page and the four manual steps are printed.
  The menu offers a button that opens the release page.

**Harf does not update itself.** It downloads nothing and never replaces
`/Applications/Harf.app`. Two reasons, and neither goes away by writing more
code:

* The build is not notarised, so a downloader would have nothing trustworthy to
  verify what it fetched *against*. The only checksum for a release DMG is
  published in the same GitHub release as the DMG, so anything able to serve a
  bad file can serve a matching hash beside it. Homebrew's `sha256` is different
  in kind: it lives in `Casks/harf.rb`, in a tap you trusted when you installed,
  and Homebrew checks the download against it. Delegating to `brew` is the point.
* Replacing the bundle under a running copy is exactly what the cask's
  `uninstall quit:` stanza exists to prevent. That copy holds a live keyboard
  event tap; swapping the app beneath it leaves it tapping every key you press
  with nothing behind it, and loses the words it has learned since its last save.

`--update` exits `0` when there is nothing to install, non-zero when the check
itself failed — so a script can tell "up to date" from "could not find out". The
likeliest failure is GitHub's rate limit, which allows a limited number of
unauthenticated requests an hour per address and is shared by everyone behind one
NAT; it is reported as a rate limit rather than as the bare `403` it arrives as.

## Inspecting a decision

No permissions required for any of these:

```
swift run Harf --render "HC MV; HKH HSMDIH HGDML"
swift run Harf --score  "please send me the report"
swift run Harf --decide "HC MV; HKH HSMDIH HGDML" [--lang en|ar] [--aggressiveness balanced]
swift run Harf --eval   Tests/DodomaCoreTests/Fixtures/corpus.tsv
```

- `--render` maps the Latin text to US/ANSI key codes and prints what those key
  codes would produce under every enabled keyboard layout, once per caps mode.
  For the example above the Arabic lines read `اذ ودك انا اسويها اليوم`.
- `--score` prints the English and Arabic bigram, dictionary-coverage and
  combined scores for the text.
- `--decide` replays the text as keystrokes under the layout it was typed on
  (guessed from the script unless `--lang` says otherwise), then prints the
  candidate region, both scores, the caps mode chosen, the guards that fired and
  the verdict.
- `--eval` runs a labelled `text<TAB>expected` corpus and prints a confusion
  matrix with per-class precision and recall. It exits non-zero if any row
  labelled `ignore` was auto-applied.

`--decide` and `--eval` need both an English and an Arabic input source enabled
on the machine.

`--preview-cards` opens a floating window showing the suggestion card and the
learned-word card, rebuilding them every two seconds so their entrances replay.
It exists because both are otherwise reachable only by reproducing what raises
them — a specific phrase in a specific layout, or a word reaching its tenth
sighting — which is a poor way to look at an animation. It must be run from the
bundle:

```
build/Harf.app/Contents/MacOS/Harf --preview-cards
```
