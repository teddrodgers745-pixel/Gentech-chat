#!/usr/bin/env python3
# Copyright (c) 2026 Minkail. All rights reserved.
"""Idempotent patch of the freshly generated android/ platform.

Runs in CI after `flutter create`. Performs:
  1. INTERNET permission + app label in AndroidManifest.xml;
  2. applicationId -> com.minkail.gentech_lab;
  3. release signing from android/key.properties in app/build.gradle.kts
     (without this the generated template signs release with a fresh
     debug key on every CI runner and Android refuses in-place updates);
  4. proguard-rules.pro for R8: PDFBox-Android (read_pdf_text, L28)
     references optional JPEG2000 classes (com.gemalto.jp2) that are
     not bundled; without -dontwarn the release minify step fails.
     We only extract text, JPX image decoding is never used;
  5. full rewrite of res/values/styles.xml and res/values-night/styles.xml
     so windowBackground and windowSplashScreenBackground are #1B1A19
     (warm charcoal, matches the in-app splash);
  6. foreground service of generation (L42): permissions
     FOREGROUND_SERVICE, FOREGROUND_SERVICE_DATA_SYNC and
     POST_NOTIFICATIONS plus the dataSync service declaration, so a
     generation survives the app being backgrounded;
  7. native ABIs limited to arm64-v8a + armeabi-v7a (Tedd's final
     decision 2026-12-24: keep 32-bit devices, drop x86_64
     emulators/Chromebooks; universal APK with OCR was 175.8 MB).
     abiFilters alone is NOT enough: the Flutter Gradle plugin
     overrides it from target platforms (verified on build #973,
     whose APK still contained lib/x86_64), so a packaging
     jniLibs exclude for lib/x86_64/** enforces it at packaging.

Cosmetic steps are safe to run repeatedly and never fail the build.
The signing step is NOT cosmetic: if it cannot wire the release key
it fails the build instead of silently shipping a debug-signed APK.
The abiFilters step is NOT cosmetic either: if it cannot restrict
the ABIs it fails the build instead of silently shipping a
universal APK.
"""

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP_LABEL = "GenTech Chat"
APPLICATION_ID = "com.minkail.gentech_lab"
SPLASH_BG = "#1B1A19"

# Разрешения, добавляемые в AndroidManifest.xml (идемпотентно).
PERMISSIONS = (
    "android.permission.INTERNET",
    "android.permission.RECORD_AUDIO",
    # L42: foreground service генерации. Тип dataSync требует своё
    # разрешение на Android 14+ вдобавок к FOREGROUND_SERVICE;
    # POST_NOTIFICATIONS запрашивается в рантайме на Android 13+.
    "android.permission.FOREGROUND_SERVICE",
    "android.permission.FOREGROUND_SERVICE_DATA_SYNC",
    "android.permission.POST_NOTIFICATIONS",
)

GENERATION_SERVICE = (
    "app.gentech.gentech_downloads.GenerationForegroundService"
)
GENERATION_SERVICE_XML = (
    f'<service android:name="{GENERATION_SERVICE}" '
    'android:exported="false" '
    'android:foregroundServiceType="dataSync"/>'
)

STYLES_TEMPLATE = """<?xml version="1.0" encoding="utf-8"?>
<!-- Patched by tools/android_patch.py: warm charcoal splash background. -->
<resources>
    <style name="LaunchTheme" parent="@android:style/{launch_parent}">
        <item name="android:windowBackground">{bg}</item>
        <item name="android:windowSplashScreenBackground">{bg}</item>
        <item name="android:windowSplashScreenAnimatedIcon">@mipmap/ic_launcher</item>
        <item name="android:forceDarkAllowed">false</item>
        <item name="android:windowFullscreen">false</item>
        <item name="android:windowLayoutInDisplayCutoutMode">shortEdges</item>
    </style>
    <style name="NormalTheme" parent="@android:style/{normal_parent}">
        <item name="android:windowBackground">?android:colorBackground</item>
    </style>
</resources>
"""


def patch_manifest() -> None:
    """Permissions, label and the L42 generation foreground service.

    Raises on any problem: without the service declaration and its
    permissions the generation dies in the background again (or the
    service crashes on Android 14+), so failing the build is the
    correct outcome instead of silently shipping that.
    """
    path = ROOT / "android" / "app" / "src" / "main" / "AndroidManifest.xml"
    if not path.exists():
        raise FileNotFoundError(
            f"android_patch: {path} not found, cannot declare "
            "the generation foreground service"
        )
    text = path.read_text(encoding="utf-8")
    for perm in PERMISSIONS:
        if perm not in text:
            if "<application" not in text:
                raise ValueError(
                    "android_patch: <application> not found in manifest, "
                    f"cannot add permission {perm}"
                )
            text = text.replace(
                "<application",
                f'<uses-permission android:name="{perm}"/>\n    <application',
                1,
            )
    if GENERATION_SERVICE not in text:
        if "</application>" not in text:
            raise ValueError(
                "android_patch: </application> not found in manifest, "
                "cannot declare the generation foreground service"
            )
        text = text.replace(
            "</application>",
            f"        {GENERATION_SERVICE_XML}\n    </application>",
            1,
        )
    text = re.sub(
        r'android:label="[^"]*"',
        f'android:label="{APP_LABEL}"',
        text,
        count=1,
    )
    path.write_text(text, encoding="utf-8")
    print(
        "android_patch: manifest patched (permissions + label + "
        "generation foreground service dataSync)"
    )


def patch_application_id() -> None:
    for name in ("build.gradle", "build.gradle.kts"):
        path = ROOT / "android" / "app" / name
        if not path.exists():
            continue
        text = path.read_text(encoding="utf-8")
        text, n = re.subn(
            r'applicationId(\s+)("[^"]*")',
            rf'applicationId\1"{APPLICATION_ID}"',
            text,
            count=1,
        )
        if n:
            path.write_text(text, encoding="utf-8")
            print(f"android_patch: applicationId -> {APPLICATION_ID}")
        else:
            print(f"android_patch: applicationId not found in {name}, skip")
        return
    print("android_patch: app/build.gradle not found, skip")


def patch_styles() -> None:
    variants = {
        "values": ("Theme.Light.NoTitleBar", "Theme.Light.NoTitleBar"),
        "values-night": ("Theme.Black.NoTitleBar", "Theme.Black.NoTitleBar"),
    }
    for folder, (launch_parent, normal_parent) in variants.items():
        path = ROOT / "android" / "app" / "src" / "main" / "res" / folder / "styles.xml"
        if not path.exists():
            print(f"android_patch: {path} not found, skip")
            continue
        content = STYLES_TEMPLATE.format(
            launch_parent=launch_parent,
            normal_parent=normal_parent,
            bg=SPLASH_BG,
        )
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
        print(f"android_patch: {folder}/styles.xml rewritten (bg {SPLASH_BG})")


SIGNING_LOADER = """import java.io.FileInputStream
import java.util.Properties

// Patched by tools/android_patch.py: release signing from key.properties.
// No silent debug fallback: a missing key.properties fails the build.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (!keystorePropertiesFile.exists()) {
    error("android/key.properties not found: release signing is required, refusing debug fallback")
}
keystoreProperties.load(FileInputStream(keystorePropertiesFile))

"""

SIGNING_CONFIG = """    signingConfigs {
        create("release") {
            keyAlias = keystoreProperties["keyAlias"] as String
            keyPassword = keystoreProperties["keyPassword"] as String
            storeFile = file(keystoreProperties["storeFile"] as String)
            storePassword = keystoreProperties["storePassword"] as String
        }
    }
"""


def patch_signing() -> None:
    """Wire android/key.properties into the release build type.

    Raises on any problem: shipping a debug-signed release APK breaks
    in-place updates, so failing the build is the correct outcome.
    """
    path = ROOT / "android" / "app" / "build.gradle.kts"
    if not path.exists():
        raise FileNotFoundError(f"android_patch: {path} not found, cannot wire release signing")
    text = path.read_text(encoding="utf-8")
    if "key.properties" in text and 'signingConfigs.getByName("release")' in text:
        print("android_patch: release signing already wired, skip")
        return
    if "key.properties" not in text:
        text = SIGNING_LOADER + text
    if 'create("release")' not in text:
        marker = "    buildTypes {"
        if marker not in text:
            raise ValueError("android_patch: buildTypes block not found in build.gradle.kts")
        text = text.replace(marker, SIGNING_CONFIG + marker, 1)
    text, n = re.subn(
        r'signingConfig\s*=\s*signingConfigs\.getByName\("debug"\)',
        'signingConfig = signingConfigs.getByName("release")',
        text,
        count=1,
    )
    if n == 0 and 'signingConfigs.getByName("release")' not in text:
        raise ValueError(
            "android_patch: release signingConfig line not found in build.gradle.kts"
        )
    path.write_text(text, encoding="utf-8")
    print("android_patch: release signing wired from key.properties")


PROGUARD_RULES = """# Patched by tools/android_patch.py (L28-documents).
# PDFBox-Android references optional JPEG2000 decoder classes that are
# not bundled in the APK; text extraction never touches them, but R8
# fails the release build on the missing class without this rule.
-dontwarn com.gemalto.jp2.**
"""


def patch_proguard() -> None:
    """Write proguard-rules.pro and wire it into the release build type.

    Raises on any problem: without the rule R8 fails minifyRelease,
    so failing here with a clear message is the correct outcome.
    """
    app_dir = ROOT / "android" / "app"
    rules = app_dir / "proguard-rules.pro"
    if not rules.exists() or "com.gemalto.jp2" not in rules.read_text(
        encoding="utf-8", errors="ignore"
    ):
        rules.write_text(PROGUARD_RULES, encoding="utf-8")
    path = app_dir / "build.gradle.kts"
    if not path.exists():
        raise FileNotFoundError(
            f"android_patch: {path} not found, cannot wire proguard rules"
        )
    text = path.read_text(encoding="utf-8")
    if "proguard-rules.pro" in text:
        print("android_patch: proguard rules already wired, skip")
        return
    marker = 'signingConfig = signingConfigs.getByName("release")'
    if marker not in text:
        raise ValueError(
            "android_patch: release signingConfig line not found, "
            "cannot wire proguard rules"
        )
    text = text.replace(
        marker,
        marker
        + '\n            proguardFiles('
        + 'getDefaultProguardFile("proguard-android-optimize.txt"), '
        + '"proguard-rules.pro")',
        1,
    )
    path.write_text(text, encoding="utf-8")
    print("android_patch: proguard rules wired for R8 (PDFBox JP2)")


ABI_FILTERS_BLOCK = """        // Patched by tools/android_patch.py: arm64-v8a + armeabi-v7a only.
        ndk {
            abiFilters.add("arm64-v8a")
            abiFilters.add("armeabi-v7a")
        }
"""


def patch_abi_filters() -> None:
    """Restrict packaged native libraries to arm64-v8a + armeabi-v7a.

    Raises on any problem: silently shipping a universal APK is
    the failure this prevents. x86_64 emulators/Chromebooks will
    not install the resulting build; 32-bit armeabi-v7a devices
    stay supported. That is Tedd's final decision of 2026-12-24.
    """
    path = ROOT / "android" / "app" / "build.gradle.kts"
    if not path.exists():
        raise FileNotFoundError(
            f"android_patch: {path} not found, cannot restrict ABIs"
        )
    text = path.read_text(encoding="utf-8")
    if "abiFilters" in text:
        if ABI_FILTERS_BLOCK.strip() in text and text.count("abiFilters") == 2:
            print("android_patch: abiFilters already arm64-v8a + armeabi-v7a, skip")
            return
        raise ValueError(
            "android_patch: unexpected abiFilters already present in "
            "build.gradle.kts, refusing to guess"
        )
    match = re.search(r"^([ \t]*)defaultConfig[ \t]*\{[ \t]*$", text, re.M)
    if not match:
        raise ValueError(
            "android_patch: defaultConfig block not found in build.gradle.kts"
        )
    text = text[: match.end()] + "\n" + ABI_FILTERS_BLOCK.rstrip("\n") + text[match.end() :]
    path.write_text(text, encoding="utf-8")
    print("android_patch: abiFilters restricted to arm64-v8a + armeabi-v7a")


ABI_PACKAGING_BLOCK = """
// Patched by tools/android_patch.py: drop x86_64 native libraries.
// abiFilters alone does not hold (Flutter Gradle plugin overrides
// it, build #973 APK still shipped lib/x86_64); packaging exclude
// is what actually keeps x86_64 out of the APK.
android {
    packaging {
        jniLibs {
            excludes.add("lib/x86_64/**")
        }
    }
}
"""


def patch_abi_packaging() -> None:
    """Exclude lib/x86_64/** from packaging, fail-closed.

    arm64-v8a + armeabi-v7a stay (Tedd's final decision
    2026-12-24). Raises if the block cannot be wired: silently
    shipping x86_64 again is the failure this prevents.
    """
    path = ROOT / "android" / "app" / "build.gradle.kts"
    if not path.exists():
        raise FileNotFoundError(
            f"android_patch: {path} not found, cannot exclude x86_64"
        )
    text = path.read_text(encoding="utf-8")
    if 'excludes.add("lib/x86_64/**")' in text:
        if text.count('excludes.add("lib/x86_64/**")') == 1:
            print("android_patch: x86_64 packaging exclude already wired, skip")
            return
        raise ValueError(
            "android_patch: duplicate x86_64 packaging excludes in "
            "build.gradle.kts, refusing to guess"
        )
    if "jniLibs" in text:
        raise ValueError(
            "android_patch: unexpected jniLibs block already present in "
            "build.gradle.kts, refusing to guess"
        )
    path.write_text(text.rstrip("\n") + "\n" + ABI_PACKAGING_BLOCK,
                    encoding="utf-8")
    print("android_patch: lib/x86_64/** excluded from packaging")


def main() -> None:
    patch_signing()  # not cosmetic: failure must fail the build
    patch_proguard()  # not cosmetic either: R8 fails without it
    patch_abi_filters()  # not cosmetic: no silent universal APK
    patch_abi_packaging()  # not cosmetic: Flutter overrides abiFilters
    patch_manifest()  # not cosmetic: L42 generation foreground service
    for step in (patch_application_id, patch_styles):
        try:
            step()
        except Exception as exc:  # cosmetics never fail the build
            print(f"android_patch: {step.__name__} skipped: {exc}", file=sys.stderr)
    print("android_patch: done")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"android_patch: error: {exc}", file=sys.stderr)
        sys.exit(1)
