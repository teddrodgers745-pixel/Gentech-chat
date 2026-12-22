#!/usr/bin/env python3
# Copyright (c) 2026 Minkail. All rights reserved.
"""Idempotent patch of the freshly generated android/ platform.

Runs in CI after `flutter create`. Performs:
  1. INTERNET permission + app label in AndroidManifest.xml;
  2. applicationId -> com.minkail.gentech_lab;
  3. release signing from android/key.properties in app/build.gradle.kts
     (without this the generated template signs release with a fresh
     debug key on every CI runner and Android refuses in-place updates);
  4. full rewrite of res/values/styles.xml and res/values-night/styles.xml
     so windowBackground and windowSplashScreenBackground are #1B1A19
     (warm charcoal, matches the in-app splash).

Cosmetic steps are safe to run repeatedly and never fail the build.
The signing step is NOT cosmetic: if it cannot wire the release key
it fails the build instead of silently shipping a debug-signed APK.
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
    path = ROOT / "android" / "app" / "src" / "main" / "AndroidManifest.xml"
    if not path.exists():
        print("android_patch: manifest not found, skip")
        return
    text = path.read_text(encoding="utf-8")
    for perm in PERMISSIONS:
        if perm not in text:
            text = text.replace(
                "<application",
                f'<uses-permission android:name="{perm}"/>\n    <application',
                1,
            )
    text = re.sub(
        r'android:label="[^"]*"',
        f'android:label="{APP_LABEL}"',
        text,
        count=1,
    )
    path.write_text(text, encoding="utf-8")
    print("android_patch: manifest patched (permissions + label)")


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


def main() -> None:
    patch_signing()  # not cosmetic: failure must fail the build
    for step in (patch_manifest, patch_application_id, patch_styles):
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
