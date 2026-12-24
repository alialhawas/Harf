# Building and releasing

## Install

The bundle identifier is `com.ali.dodoma` and the default signing identity for
local builds is `Dodoma Dev`, both left over from the working name. Neither is user-visible, and
changing the identifier would make macOS treat Harf as a different application
and drop its Accessibility and Input Monitoring grants, so they stay.

### From a release

Download the disk image, drag the app to Applications, and grant the two
permissions it asks for.

macOS will refuse to open it the first time. The build is signed but not
notarised, so Gatekeeper treats it exactly as it treats any unnotarised
download. To open it anyway: **System
Settings → Privacy & Security**, scroll to the message naming Harf, and press
**Open Anyway**. That is once, not every launch.

### With Homebrew

Harf installs from its own tap:

    brew tap alialhawas/harf
    brew install --cask alialhawas/harf/harf

Homebrew 6 refuses to load a cask from any tap outside its own index unless you
have trusted it. Installing by its fully qualified name is the trust: it grants
trust to that one cask and nothing else, which is why there is no `brew trust`
step above. `brew trust alialhawas/harf` is the alternative — it trusts the
whole tap, present and future, and then the short name `brew install harf`
works. Prefer the qualified form.

Homebrew 6 does not tap on your behalf, so the `brew tap` line is required.

To upgrade it later:

    brew upgrade --cask alialhawas/harf/harf

That quits the running copy before replacing the bundle, which it has to: Harf
holds a keyboard event tap, and deleting the bundle from under it would leave it
tapping the keyboard with no app behind it. `harf --update` runs this for you
after checking whether there is anything to install.

macOS will still refuse the app the first time, because it is not notarised.
Allow it once under **System Settings → Privacy & Security → Open Anyway**.

`--no-quarantine` would skip that prompt, and this page will not recommend it.
The flag turns Gatekeeper off for the install, and Harf asks for the two most
powerful permissions macOS grants — that is precisely the combination where the
check is worth keeping.

It is not in `homebrew/cask` itself, which is what would make a bare
`brew install harf` work with no tap line at all. Two separate bars stand in the
way, and only one of them is about popularity:

* **Gatekeeper.** `homebrew/cask` requires that an app Gatekeeper can assess
  passes its checks, and that installing it never requires Gatekeeper to be
  bypassed. An unnotarised build fails that outright, so no amount of
  popularity would get this in as it stands.
* **Notability.** At least 225 stars, 90 forks or 90 watchers for a
  self-submission by the repository owner — 75 stars if someone else submits it
  — on a repository at least 30 days old.

The first is the one that matters, and it is the same $99 as everything else on
this page. A tap needs neither.

The cask also puts the binary on your PATH as `harf`, so every setting is
readable and writable from a shell:

    harf --status                  # every setting, permission and list
    harf --set confident 70        # fix short words scoring 70% or better
    harf --set buffer 60           # hold fewer keystrokes in memory
    harf --set idle 5              # drop them after 5s of silence
    harf --set learn off           # stop learning words, erase the file
    harf --policy com.apple.Terminal off
    harf --words add kubectl --lang en
    harf --decide "hgsghl ugd;l"   # why it would or would not act
    harf --help

### Building it yourself

    scripts/make-cert.sh    # once — a stable signing identity, so the
                            # permission grants survive rebuilds
    make install            # build, sign, install to /Applications, launch

`make dmg` produces the disk image.

### What proper distribution would take

Everything above works, and none of it is how a shipped Mac app should feel. The
Gatekeeper friction has one cause: the app is not notarised. Fixing that is not a
code change:

| | | |
|---|---|---|
| Hardened runtime | required by Apple before it will notarise | done — every build |
| Secure timestamp | required by Apple before it will notarise | done — Developer ID builds |
| Apple Developer Program | $99/year | you |
| Developer ID Application certificate | issued by Apple, replaces the Apple Development certificate releases are signed with today | you |
| Notarisation and stapling | `scripts/release.sh` runs both | done |

The build already carries the hardened runtime, and it needs no entitlement
exceptions to do so: Accessibility and Input Monitoring are TCC grants rather
than entitlements, so there is no entitlements file to get wrong. Only the
certificate is missing.

Once the Developer Program membership is active:

```
scripts/devid-setup.sh request           # makes a signing request to upload
# ... download the certificate from developer.apple.com ...
scripts/devid-setup.sh install ~/Downloads/developerID_application.cer

xcrun notarytool store-credentials harf-notary \
    --apple-id <you@example.com> --team-id <TEAMID> \
    --password <app-specific-password>   # from appleid.apple.com, not your
                                         # account password

SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE=harf-notary \
TAP_REPO=alialhawas/homebrew-harf \
    ./scripts/release.sh
```

The private key is generated locally and never sent to Apple; only the signing
request, which carries the public half, is uploaded.

The release script refuses to start if the working tree is dirty, if `HEAD` has
not been pushed (GitHub cannot tag a commit it has never seen), if the signing
identity is not in the keychain, if `NOTARY_PROFILE` is set and the identity is
not a Developer ID, or if the notary profile does not exist — the failures that
otherwise surface only after a build has been uploaded.

The keychain check is the important one. `make sign` falls back to ad-hoc
signing when the identity is missing, and an ad-hoc build has a different
designated requirement every time, so publishing one drops the Accessibility
and Input Monitoring grants of everyone who updates. Local builds keep the
fallback; a release has to ask for it with `ALLOW_ADHOC=1`.

Each run bumps `CFBundleVersion` in `Resources/Info.plist` before building,
tags the exact commit that was built (`--target`), rewrites `Casks/harf.rb`
with the new version and checksum, and commits both so the tree is clean
afterwards. It does not push that commit.

With that, the disk image opens with a double-click and no warning, and the
Homebrew cask installs without a prompt. Nothing else about the app changes,
with one exception worth expecting: a Developer ID signature is a different
designated requirement from the current one, so the first notarised build
you install will ask for Accessibility and Input Monitoring again.

### 1. A stable code-signing identity (once)

```
scripts/make-cert.sh
```

Harf needs Accessibility and Input Monitoring permissions, and macOS ties
those grants to the app's code signature. An ad-hoc signature
(`codesign --sign -`) changes on every rebuild, so macOS treats each build as a
new app and drops the grants, forcing re-approval after every `make install`.

`scripts/make-cert.sh` creates a self-signed code-signing certificate named
Dodoma Dev in the login keychain and trusts it for code signing. The script
asks for the login keychain password (to set the key partition list) and may
raise a GUI trust prompt. It is idempotent; re-running it when the identity
exists is a no-op.

Building without the certificate still works — `make sign` falls back to ad-hoc
signing and prints a warning.

### 2. Build and install

```
make install
```

This builds in release, assembles `build/Harf.app`, signs it, copies it to
`/Applications` and launches it. Install to `/Applications` rather than running
from `build/`: start-at-login registers whatever copy is running, and a login
item pointing into a build directory breaks the first time you `make clean`.

### 3. Grant the two permissions

On a machine with neither grant, the first launch opens a short onboarding
window — the only time Harf brings itself to the front. It has a button for
each System Settings pane and ticks each one off as the grant lands. Press
**Done** when finished; it will not open itself again. Menu → **Onboarding…**
reopens it.

Without the window, the same thing from the menu-bar item:

1. **Open Accessibility Settings…** → enable Harf under
   Privacy & Security → Accessibility.
2. **Open Input Monitoring Settings…** → enable Harf under
   Privacy & Security → Input Monitoring.

The menu's status line refreshes every two seconds, so it flips to
`Active (capturing)` without a restart.

### 4. Start at login

Settings → General → **Start Harf at login**. This registers the running copy
with `SMAppService`. macOS may hold the registration back pending approval, in
which case the window says so and offers a link to
System Settings → General → Login Items.

## Manual verification runbook

[`docs/manual-checklist.md`](manual-checklist.md) is the full 152-row
verification pass: permissions and capture, the automatic fix, the safety layer,
suggestions, undo, and the settings surface, with the expected outcome for each
and the must-run rows marked. Nothing in it can be checked by the test
suite, and the destructive path is live in every application by default, so it
is worth a run before trusting a build.

## Building from source

- macOS 14 or newer.
- Swift 5.9 or newer, from the Xcode Command Line Tools
  (`xcode-select --install`). `Package.swift` declares
  `swift-tools-version: 5.9`; the package is developed and tested against
  Swift 6.2 in language mode 5.
- No Xcode project; everything builds from `Package.swift` via `make`.

```
make build      # swift build -c release
make bundle     # assemble build/Harf.app
make sign       # sign the bundle
make install    # build + bundle + sign, install to /Applications, launch
make run        # build + bundle + sign, launch from build/ without installing
make test       # swift test
make fixtures   # re-snapshot the ABC/Arabic uchr tables used by renderer tests
make ngrams     # regenerate the language models (uv run Tools/build-ngrams.py)
make eval       # run the labelled detection corpus
make logs       # stream os_log output for subsystem com.ali.dodoma
make clean      # remove .build and build
```

The package is three targets: `DodomaCore` (the layout engine, the language
models, the decision function and the undo bookkeeping — all pure), `DodomaAppKit`
(the event tap, the injector, the windows and the menu) and a `Harf`
executable that is nothing but the entry point, so that the app-side state
machines can be driven from a test target.

## Removal

Remove it the way it was installed. The two paths are not interchangeable:
running the script against a Homebrew install deletes the bundle out from under
the cask and leaves a dangling `harf` on your PATH, so `uninstall.sh` detects
that case and stops rather than proceeding.

**Installed with Homebrew:**

```
brew uninstall --zap --cask alialhawas/harf/harf
```

`--zap` is the part that matters. Without it Homebrew removes the app and
leaves your preferences, caches, saved window state and — the only file derived
from what you typed — your learned words behind. With it, all four go:

```
~/Library/Application Support/Harf      # lexicon.json, the learned words
~/Library/Preferences/com.ali.dodoma.plist
~/Library/Caches/com.ali.dodoma
~/Library/Saved Application State/com.ali.dodoma.savedState
```

**Installed from a checkout:**

```
scripts/uninstall.sh   # quit, delete /Applications/Harf.app and the learned
                       # words, reset both grants
scripts/reset-tcc.sh   # reset the two privacy grants only
```

`uninstall.sh` deletes `~/Library/Application Support/Harf` along with the
bundle, so the learned-word file does not outlive the app. It reports each
privacy grant separately and exits non-zero if either could not be reset, since
a grant left standing for an app that is gone is the case worth acting on. It
leaves your preferences alone; `defaults delete com.ali.dodoma` removes those.

`uninstall.sh` also deliberately leaves the Dodoma Dev certificate, its private
key and its trust setting in the login keychain, so that reinstalling does not
require another `make-cert.sh` run. To remove those too:

```
security delete-identity -c "Dodoma Dev" -t "$HOME/Library/Keychains/login.keychain-db"
```
