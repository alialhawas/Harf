# Troubleshooting

**The status line is stuck on "Needs … permission".** macOS caches the grant
against the code signature. If you have rebuilt with an ad-hoc signature, the
grant belongs to the previous build. Run `scripts/make-cert.sh`,
`make install`, then reset and re-grant:

```
scripts/reset-tcc.sh    # resets the two privacy grants only
```

Then remove any stale `Harf` entries from both System Settings panes with the
`−` button before re-adding the new build.

**Nothing is being fixed.** Check, in order: the status line says
`Active (capturing)`; `make logs` shows `language models loaded in NNN ms` and
not `language models failed to load`; the application is not set to *Off* or
*Suggest only* in Settings → Applications; both an English and an Arabic input
source are enabled in System Settings → Keyboard.

**"degraded, click suggestions to accept".** macOS disabled the event tap twice
inside a minute — usually because the system decided Harf was too slow to
respond. Harf stops consuming events for the rest of the session as a
precaution: ⇥ and Esc go back to being the application's keys, and suggestion
cards are accepted by clicking them. Quitting and relaunching clears it.

**A fix went wrong.** ⌘⌥Z within 30 seconds. If that window has passed, the
application's own ⌘Z also works — the injection looks like ordinary typing to
it, so it may take several presses.

**Logs.**

```
make logs   # log stream --debug --info for subsystem com.ali.dodoma
```

The `decision` category is the only one that can carry typed text, and only when
debug logging is on. Turn it on from Settings → General, or:

```
defaults write com.ali.dodoma debugLogging -bool YES
```

The settings switch clears that key when you switch it off; `defaults write …
-bool NO` also works.

**The debug window.** Menu → **Debug Window** shows the live buffer, the last
decision with both scores and the guards that fired, and the last 50 key events.
Its contents are sensitive — it is the one place typed text is displayed.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="debug-window-dark.gif">
  <source media="(prefers-color-scheme: light)" srcset="debug-window-light.gif">
  <img src="debug-window-light.gif" alt="Animation of the Harf Debug window: the keys hgsghl ugd;l are typed one by one into the buffer and the event table, then Harf evaluates them (verdict autoApply, scores 0.13 / 0.90), replaces them with السلام عليكم and clears the buffer." width="560">
</picture>

1. Each key of `hgsghl ugd;l` lands in **Buffer** (Keys counts up to 12) and
   adds a row to the top of the event table.
2. When typing pauses, here about 0.3 seconds after the last key, Harf evaluates
   the 12 keys and **Decisions** fills in: verdict `autoApply`, scores
   0.13 / 0.90, no guards.
3. The fix is written (12 characters deleted, `السلام عليكم` inserted, result
   `applied`) and the buffer is cleared, so Last reset reads `manual`.

| Part | What it shows | In the example |
| --- | --- | --- |
| Buffer text | The text of the keys held since the last reset; `(empty)` when none. | `hgsghl ugd;l`, then `(empty)` |
| Keys | How many keystrokes are held, at most the `buffer` setting. | 12, then 0 |
| Last reset | Why the buffer was last cleared: `manual` (Harf cleared it, as after a fix or a pause), `enterKey`, `tabKey`, `escapeKey`, `arrowNav`, `modifierChord`, `mouseDown`, `appChanged`, `inputSourceChanged`, `idleTimeout`, `secureInput` and a few others. | `—`, then `manual` |
| Frontmost | The bundle identifier of the app in front. | `com.apple.TextEdit` |
| Region (first line of Decisions) | The typed text the last evaluation looked at. It always runs to the end of the buffer. | `hgsghl ugd;l` |
| Verdict | `autoApply` (fix it), `suggest` (offer a card), `ignore` (leave it) or `skipped` (not evaluated: paused, app set to `off`, secure input or a password field, or no English and Arabic layout pair). | `autoApply` |
| cur / alt | How much the text reads as the current layout's language, and the same keys through the other layout, from 0 to 1. Blends letter-pair shape with known words. | 0.13 / 0.90 |
| Guards | Checks that veto a rewrite, or `none`: `urlOrPath`, `digitsAdjacent`, `identifierCase`, `consecutivePunct`, `shortSingleToken`, `currentLangCoverage`, `mixedScriptToken`, `recentlyUndone`. One blocks an automatic fix; two also block a card. | `none` |
| Policy | The app's mode: `normal`, `suggestOnly` or `off`. | `normal` |
| Took | How long the language check took. With fast correction on, the check can run while you type, so this can be well under a millisecond. | 0.4 ms |
| Reason | Set only when nothing is fixed: why it was ignored or skipped (for example `no candidate region`, `paused`), or `spelling` for a spelling card. | `—` |
| Delete | Characters removed in front of the caret. | 12 |
| Insert | The text written in their place. | `السلام عليكم` |
| Result | What happened to the fix: `applied`, `undone`, `flipped`, `flip unverified`, `failed: …`, or `downgraded: …` when an automatic fix became a card. `—` until a fix is written. | `applied` |
| code | The hardware key code, the same under any layout; `mouse` for a click. | 4 is the H key, 49 the space bar |
| mods | Modifier keys held: fn ⇪ ⌃ ⌥ ⇧ ⌘. | none |
| text | What the key typed under the active layout; `·` when nothing. | `h`, `g`, `s`, … |
| action | What the buffer did with it: `append`, `backspace`, `ignore` (a lone modifier key) or `reset(reason)`. | `append` |
| age | Seconds from the key to the buffer's latest update. Newest key first. | 0.3s to 1.5s after the fix |

## Nothing happens in one particular app

Before deleting anything, Harf asks the focused app what text sits in front of
the caret, and refuses to rewrite what it cannot confirm. Most apps answer.
Some do not: an app that draws its editor in a **WKWebView** — a native app with
a web view inside it, as opposed to an Electron app like Slack — generally
cannot answer, so fixes there are offered as a suggestion rather than applied.

If you trust a specific app, list it in `axVerifySkip` and Harf will act on
its own record of your keystrokes there instead:

    /usr/bin/python3 - <<'EOF'
    import subprocess, plistlib, json
    raw = subprocess.run(["defaults","export","com.ali.dodoma","-"],capture_output=True).stdout
    d = plistlib.loads(raw); s = json.loads(bytes(d["settings"]).decode())
    s["axVerifySkip"] = sorted(set(s.get("axVerifySkip", [])) | {"com.example.app"})
    d["settings"] = json.dumps(s, separators=(",",":")).encode()
    open("/tmp/dodoma.plist","wb").write(plistlib.dumps(d))
    EOF
    defaults import com.ali.dodoma /tmp/dodoma.plist
    harf --quit; open /Applications/Harf.app

The undo hotkey is the safety net for those apps, since the screen is no longer
being checked before the delete.
