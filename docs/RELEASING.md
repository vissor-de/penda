# Releasing Penda

Visar's checklist for a release. The scripts never touch git or GitHub; every step that publishes is done by hand.

**Released:** 1.0.0, Dec 18 2026 (step RP3): https://github.com/vissor-de/penda/releases/tag/v1.0.0. The steps below stay for the next release; step a is done for good.

a. **Update key, once (done for 1.0.0: public key `QGenxNkC…` in `app/project.yml`; the private key is in the login Keychain, its backup at `~/Desktop/Penda-sparkle-private-key.txt`, outside the repo and in `.gitignore`).** Run `scripts/sparkle-keys.sh`. It creates the EdDSA update key: the private key goes into your login Keychain and stays there, and the script prints the public key. Paste it into `app/project.yml` as `SUPublicEDKey`, in place of `SET_BY_sparkle-keys.sh`. Until then Check for Updates is off. Keep a backup of the private key (Sparkle's `generate_keys -x <file>` exports it); without it no later update can be signed.

   **The hand-sessions entitlement (HR2, RP1).** Local builds carry the development-only `com.apple.security.temporary-exception.files.home-relative-path.read-write` entitlement (its value `/Desktop/Penda/debug/sessions/`), so hand sessions record. `scripts/make-dmg.sh` removes it automatically: it signs the staged app with the built app's entitlements minus that key, and fails if the key is still in the staged app or in the app inside the mounted DMG (checked with `codesign -d --entitlements`). Nothing to do by hand. Without it Penda never records hand sessions, even if the folder exists.

b. **DMG.** Run `scripts/make-dmg.sh`. It builds Release, signs ad hoc with the hardened runtime and the app's entitlements, checks the signature, and writes `dist/Penda-<version>.dmg`. It prints the size and SHA-256.

   **Signing (SG1).** Every build, Debug and Release, from Xcode or `xcodebuild`, is signed by `scripts/sign-app.sh` (the "Sign Sparkle and the app" build phase). It signs Sparkle's helpers, Sparkle and any other embedded framework or dylib ad hoc with the hardened runtime, then the app with its entitlements. `make-dmg.sh` calls the same script. Before a release, `scripts/verify-signing.sh <path to Penda.app>` must pass, on the built app and on the app inside the mounted DMG. It checks that every Mach-O in the bundle has the main binary's Team ID (all "not set" for an ad hoc build) and that `codesign --verify --deep --strict` succeeds. A mismatch is a launch crash: library validation refuses Sparkle ("different Team IDs").

   **Library validation (SG2).** Penda is not notarized. The hardened runtime stays on, with library validation disabled (`com.apple.security.cs.disable-library-validation` in the app's entitlements). Without it, dyld refuses the ad hoc Sparkle framework at launch, even though the app is ad hoc too: an ad hoc signature has no Team ID. Consistent signatures alone are not enough, and `verify-signing.sh` never loads anything. Before a release, `scripts/verify-load.sh <path to Penda.app>` must also pass, on the built app and on the app in the mounted DMG. It compiles a small program that dlopens the app's Sparkle twice. With the entitlement Sparkle must load; the control, without the entitlement, must fail with the Team ID error. The script also checks that the app's signature carries the entitlement. Release builds and `make-dmg.sh` run it automatically.

c. **Appcast.** Run `scripts/make-appcast.sh dist/Penda-<version>.dmg`. It signs the update with the key in your Keychain and writes `dist/appcast.xml`, with download links to `releases/download/v<version>/`. If the Keychain asks to allow `generate_appcast` (a script cannot answer), sign from the backup instead: `SPARKLE_KEY_FILE=~/Desktop/Penda-sparkle-private-key.txt scripts/make-appcast.sh dist/Penda-<version>.dmg` (RP3 did). The script fails if the appcast has no EdDSA signature.

d. **GitHub release.** Create the release `v<version>` on https://github.com/vissor-de/penda and attach three files: `Penda-<version>.dmg`, a byte-identical copy of it named `Penda.dmg`, and `appcast.xml`. The app reads `releases/latest/download/appcast.xml`, so every release carries its own appcast. The website's Download for Mac buttons link to `releases/latest/download/Penda.dmg`, so every release also carries the DMG under that fixed name. Keep the copy out of `dist/`: `generate_appcast` reads every DMG in `dist/` and would list it as a second update. Paste the version's notes from `CHANGELOG.md`. From the command line:

```bash
STABLE="$(mktemp -d)/Penda.dmg" && cp dist/Penda-<version>.dmg "$STABLE" && gh release create v<version> dist/Penda-<version>.dmg "$STABLE" dist/appcast.xml --title "Penda <version>" --notes-file <the version's CHANGELOG entry>
```

   Then check that `curl -sIL https://github.com/vissor-de/penda/releases/latest/download/appcast.xml` and `curl -sIL https://github.com/vissor-de/penda/releases/latest/download/Penda.dmg` both end in 200, that the second reports the DMG's size, and that both uploaded DMGs' SHA-256 match `dist/Penda-<version>.dmg` (`gh release view v<version> --json assets` lists each asset's digest).

e. **Push.** Commit and push the release's changes (version in `app/project.yml`, `CHANGELOG.md`).

For the next version, raise `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `app/project.yml` before step b.

## Website

penda.pro is built from `site-src/` (see `site-src/README.md`) into `site/` and deployed to Cloudflare Pages (project `penda`). Never edit `site/` by hand: it is rebuilt from scratch. After each app release:

1. Add the release to CHANGELOG.md; the `/releases/` page is built from it. Update the release tag link (`RELEASE_TAG`) in `site-src/generator/pages.py`.
2. Update the version number and the DMG size on the Download page in `site-src/generator/site.py` (the page text and its description meta tags), and the version in the Privacy page's update-check sentence in `site-src/generator/pages.py`.
3. Build from the repository root:

```bash
python3 site-src/build.py
```

4. Run the checks; all must pass (`compare-boards.py` needs Playwright, see `site-src/requirements.txt`):

```bash
python3 site-src/tools/check-links.py
```

```bash
python3 site-src/tools/check-rules.py
```

```bash
python3 site-src/tools/compare-boards.py
```

5. Commit `site-src/` and `site/` together, then deploy from the repository root:

```bash
npx wrangler pages deploy site --project-name penda --branch main
```
