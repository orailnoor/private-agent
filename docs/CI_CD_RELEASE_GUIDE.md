# GitHub Actions CI/CD & Dual-Channel Release Guide

> **Repository:** `nozelrosario/private-ai-agent`  
> **Workflow File:** [android-release.yml](../.github/workflows/android-release.yml)

---

## 1. Dual-Channel Release Pipeline (Beta & Stable)

PrivateAgent employs a dual-channel release pipeline using Android product flavors (`stable` vs `beta`), allowing side-by-side coexistence on the same device and safe testing of work-in-progress features without disrupting production users.

| Channel | Trigger Branch / Condition | Flavor | Package ID (`applicationId`) | App Label | GitHub Distribution Target |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Stable** | `main` branch (push tag `v*` or manual run) | `stable` | `com.orailnoor.privateagent` | `PrivateAgent` | Official GitHub Release (Latest) + Actions Artifact |
| **Beta** | `develop` branch (push) or manual run on any branch | `beta` | `com.orailnoor.privateagent.beta` | `PrivateAgent Beta` | GitHub **Pre-release** (`v*-beta.*`) + Actions Artifact |

---

## 2. Triggering Builds

### Automatic Triggers:
1. **Stable Production Release:**
   - Tag commit on `main` and push: `git tag v1.0.X && git push origin v1.0.X`.
   - CI builds the `stable` flavor (`app-stable-universal-release.apk` and split-ABI APKs) and attaches assets to an official public release.
2. **Beta Pre-release:**
   - Push to `develop`: `git push origin develop`.
   - CI builds the `beta` flavor with diagonal "BETA" launcher icons, in-app "BETA" badge, and version `v<base>-beta.<run_number>`, uploading to GitHub Pre-releases and workflow artifacts.

### Manual Triggers (`workflow_dispatch`):
You can trigger a build from **any branch** (including feature branches):
1. Navigate to the **Actions** tab on GitHub &rarr; select **Android Release & Beta Pipeline**.
2. Click **Run workflow**.
3. Select your desired branch (e.g., `develop`, `feature/xyz`, or `main`).
4. Select the **Release Channel** dropdown (`beta` or `stable`).
5. Choose whether to publish as a GitHub Pre-release (default: `true`).
6. Click **Run workflow**.

---

## 3. Side-by-Side Android Coexistence

Because the `beta` flavor uses `applicationIdSuffix = ".beta"` in `android/app/build.gradle.kts`:
- Both apps can be installed on the same phone simultaneously without overwriting each other.
- The Beta version has a dedicated diagonal "BETA" banner across launcher icons (`android/app/src/beta/res/mipmap-*`) and displays a `BETA` chip in the navigation drawer (`FlavorConfig.isBeta`).
- Shizuku provider authority automatically isolates to `${applicationId}.shizuku` (`com.orailnoor.privateagent.beta.shizuku`).
- Accessibility service label isolates to `PrivateAgent Beta Screen Control`.

---

## 4. How the CI Pipeline Works & Generating a New Release

The workflow in [android-release.yml](../.github/workflows/android-release.yml) executes:
1. Determines channel (`beta` vs `stable`), pre-release status, and `--build-name` / `--build-number` from `pubspec.yaml` and `github.run_number`.
2. Sets up Java 21 (`temurin`) and Flutter (`stable` channel with caching).
3. Runs `flutter pub get` and `flutter test`.
4. Decodes `KEYSTORE_BASE64` into `${{ runner.temp }}/release.jks` (fails immediately if any signing secret is missing).
5. Builds `app-${FLAVOR}-universal-release.apk` and split-ABI APKs (`arm64-v8a`, `armeabi-v7a`, `x86_64`), then creates `SHA256SUMS.txt`.
6. Verifies every APK signature via `apksigner verify --print-certs` (rejects ephemeral debug certs and ensures a uniform SHA-256 certificate digest across all APKs).
7. Cleans up the temporary keystore, uploads workflow artifacts, and publishes via `softprops/action-gh-release@v2`.

### Procedure to Publish a Stable Release
1. **Update the App Version** in `pubspec.yaml` (e.g. from `1.0.7+2032` to `1.0.8+2033`).
2. **Commit and Push Changes** to `main`:
   ```bash
   git add pubspec.yaml
   git commit -m "chore: bump version to v1.0.8"
   git push origin main
   ```
3. **Create and Push a Git Tag**:
   ```bash
   git tag v1.0.8
   git push origin v1.0.8
   ```
4. **Monitor the Build** at `https://github.com/nozelrosario/private-ai-agent/actions` and verify the published assets (`app-stable-universal-release.apk`, split-ABI APKs, `SHA256SUMS.txt`) under **Releases**.

---

## 5. APK Signing & In-Place Upgrades

### Persistent Release Keystore Signing (Current Setup)
In `android/app/build.gradle.kts`, release builds resolve signing credentials in the following order:
1. **CI environment variables**: `KEYSTORE_PATH`, `KEYSTORE_PASSWORD`, `KEY_ALIAS`, and `KEY_PASSWORD` (decoded from GitHub Actions secrets in `.github/workflows/android-release.yml`).
2. **Local developer keystore**: `android/key.properties` (gitignored alongside `**/*.jks` / `**/*.keystore` via `android/.gitignore`).
3. **Local-only debug fallback**: Outside CI (`CI != "true"`), if neither environment variables nor `android/key.properties` exist, release builds fall back to `signingConfigs.getByName("debug")` so local `flutter run --release` continues to work. In CI (`CI == "true"`), missing signing credentials fail the build immediately.

> [!IMPORTANT]
> GitHub Actions `ubuntu-latest` runners are ephemeral and do not preserve `~/.android/debug.keystore`. Signing release APKs with `debug` keys in CI generates a brand-new random certificate on every run, causing Android to reject updates with *"App not installed as package conflicts with an existing package"* (`INSTALL_FAILED_UPDATE_INCOMPATIBLE`).

### Configuring Repository Secrets for Forks / New Environments
1. Enable GitHub Actions on your fork and grant **Read and write permissions** under **Settings &rarr; Actions &rarr; General &rarr; Workflow permissions**.
2. Generate a persistent Android release keystore (keep an encrypted offline backup; losing it prevents future in-place upgrades):
   ```bash
   keytool -genkey -v -keystore release.jks -alias privateagent -keyalg RSA -keysize 2048 -validity 10000
   ```
3. Base64 encode the keystore:
   ```bash
   base64 -w 0 release.jks > keystore_base64.txt
   ```
4. Add repository secrets under **GitHub Repository &rarr; Settings &rarr; Secrets and variables &rarr; Actions**:
   - `KEYSTORE_BASE64`: contents of `keystore_base64.txt`
   - `KEYSTORE_PASSWORD`: keystore password
   - `KEY_ALIAS`: `privateagent`
   - `KEY_PASSWORD`: alias password
5. Optional local signing: place `release.jks` under `android/` and create `android/key.properties`:
   ```properties
   storePassword=<KEYSTORE_PASSWORD>
   keyPassword=<KEY_PASSWORD>
   keyAlias=privateagent
   storeFile=release.jks
   ```

### Upgrade Notes for End Users
- **Migrating from legacy debug-signed builds:** Any installation built before persistent release signing was enabled must be uninstalled **once** before installing the newly signed APK. All subsequent updates within the same channel (`stable` or `beta`) will install and overwrite in-place.
- **Keep the same APK variant when updating:** Flutter `--split-per-abi` adds ABI offsets (`+1000` for `armeabi-v7a`, `+2000` for `arm64-v8a`, `+3000` for `x86_64`), whereas `universal` APKs use the un-offset `versionCode`. Updating from a split-ABI APK (e.g., `arm64-v8a`) to a `universal` APK can trigger a `versionCode` downgrade error; stick to the same variant (`universal` -> `universal` or `arm64-v8a` -> `arm64-v8a`).
