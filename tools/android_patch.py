#!/usr/bin/env python3
# Copyright (c) 2026 Minkail. All rights reserved.
"""Idempotent patch of the freshly generated android/ platform.

Runs in CI after `flutter create`. Performs:
  1. INTERNET permission + app label in AndroidManifest.xml;
  2. applicationId pinned to app.gentech.gentech_chat (the id of
     every installed build; changing it breaks in-place updates
     and orphans user data, so this step is fail-closed);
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
  7. Android Backup / device-transfer rules (L49-A, revised L50):
     only the secure secrets file (Keystore ciphertext) is excluded
     from cloud backup and device-to-device transfer. Chats and
     settings in FlutterSharedPreferences.xml DO back up and restore
     on a new device (Tedd's decision 2026-12-27); they carry no
     secrets because the app migrates every legacy plain secret to
     the Keystore and scrubs the plain copy at startup, before any
     backup of the updated app can include it. Connections must be
     made again after a restore;
  9. launcher icon + splash: the GenTech «G» mark (copper arc
     on warm graphite, same geometry as lib/widgets/
     gentech_logo.dart) replaces the template icon -- adaptive
     icon XML + vector foreground, legacy mipmap PNGs rendered
     by pure-Python rasterizer below, launch_background
     layer-list and splash icon point at the same mark, so no
     green Android / Flutter template icon ships;
  8. native ABIs limited to arm64-v8a + armeabi-v7a (Tedd's final
     decision 2026-12-24: keep 32-bit devices, drop x86_64
     emulators/Chromebooks; universal APK with OCR was 175.8 MB).
     abiFilters alone is NOT enough: the Flutter Gradle plugin
     overrides it from target platforms (verified on build #973,
     whose APK still contained lib/x86_64), so a packaging
     jniLibs exclude for lib/x86_64/** enforces it at packaging.

Cosmetic steps are safe to run repeatedly and never fail the build.
The applicationId step is NOT cosmetic: if it cannot set and then
verify exactly app.gentech.gentech_chat in the generated Gradle
file it fails the build instead of silently shipping another id
(the old regex did not match the Kotlin `applicationId = "..."`
syntax at all and only that accident kept the generated id).
The signing step is NOT cosmetic: if it cannot wire the release key
it fails the build instead of silently shipping a debug-signed APK.
The abiFilters step is NOT cosmetic either: if it cannot restrict
the ABIs it fails the build instead of silently shipping a
universal APK.
"""

import math
import re
import struct
import sys
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP_LABEL = "GenTech Chat"
APPLICATION_ID = "app.gentech.gentech_chat"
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
        <item name="android:windowBackground">@drawable/launch_background</item>
        <item name="android:windowSplashScreenBackground">{bg}</item>
        <item name="android:windowSplashScreenAnimatedIcon">@drawable/gentech_splash_icon</item>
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


# One literal applicationId assignment, in every syntax the generated
# template (or a Groovy fallback) can use:
#   Kotlin:  applicationId = "app.example.app"
#   Groovy:  applicationId "app.example.app" / applicationId '...'
#   either:  applicationId.set("...") / applicationId("...")
# The closing paren of the .set(...) / (...) forms is deliberately
# not consumed, so the replacement keeps the original syntax intact.
# applicationIdSuffix is not matched: the (?![\w]) lookahead rejects
# it, so a suffix can never be mistaken for the id itself.
APPLICATION_ID_RE = re.compile(
    r"(?P<prefix>(?<![\w.])applicationId(?![\w])"
    r"(?:\s*=\s*|\s*\.\s*set\s*\(\s*|\s*\(\s*|\s+))"
    r"(?P<quote>[\"'])(?P<value>[^\"']*)(?P=quote)"
)
APPLICATION_ID_TOKEN_RE = re.compile(r"(?<![\w.])applicationId(?![\w])")


def _application_id_values(text: str, path: Path) -> list:
    """All literal applicationId values in *text*, or raise.

    Fail-closed: a token that is not a plain literal assignment
    (a variable, a concatenation, ...) is refused instead of
    guessed, because a later non-literal assignment could override
    the literal one we just pinned.
    """
    matches = list(APPLICATION_ID_RE.finditer(text))
    tokens = APPLICATION_ID_TOKEN_RE.findall(text)
    if not matches:
        raise ValueError(
            f"android_patch: no literal applicationId assignment in "
            f"{path}, refusing to ship an unverified applicationId"
        )
    if len(tokens) != len(matches):
        raise ValueError(
            f"android_patch: {len(tokens)} applicationId tokens but "
            f"{len(matches)} literal assignments in {path}, refusing "
            "to guess which one wins"
        )
    for match in matches:
        rest = text[match.end() :].lstrip()
        if rest.startswith("+"):
            raise ValueError(
                f"android_patch: applicationId is built by string "
                f"concatenation in {path}, refusing to guess its value"
            )
    return [match.group("value") for match in matches]


def patch_application_id(root=None) -> None:
    """Pin applicationId to APPLICATION_ID, fail-closed.

    Every literal assignment (defaultConfig and any flavour
    override) is rewritten to the pinned id, then the file is
    re-read and re-parsed: the build only continues if every
    assignment now reads exactly APPLICATION_ID. Any missing
    file, missing assignment or unparseable form raises instead
    of skipping, because a silently different applicationId
    breaks in-place updates and orphans user data.
    """
    base = ROOT if root is None else Path(root)
    candidates = [
        base / "android" / "app" / name
        for name in ("build.gradle.kts", "build.gradle")
        if (base / "android" / "app" / name).exists()
    ]
    if not candidates:
        raise FileNotFoundError(
            "android_patch: neither android/app/build.gradle.kts nor "
            "android/app/build.gradle found, cannot pin applicationId "
            f"to {APPLICATION_ID}"
        )
    if len(candidates) > 1:
        raise ValueError(
            "android_patch: both build.gradle.kts and build.gradle "
            "exist in android/app, refusing to guess which one "
            "Gradle would use for applicationId"
        )
    path = candidates[0]
    text = path.read_text(encoding="utf-8")
    # Raises before anything is written if the form is not a plain
    # literal assignment we can pin and verify.
    _application_id_values(text, path)
    new_text = APPLICATION_ID_RE.sub(
        lambda m: f"{m.group('prefix')}{m.group('quote')}"
        f"{APPLICATION_ID}{m.group('quote')}",
        text,
    )
    if new_text != text:
        path.write_text(new_text, encoding="utf-8")
    values = _application_id_values(path.read_text(encoding="utf-8"), path)
    if any(value != APPLICATION_ID for value in values):
        raise ValueError(
            f"android_patch: applicationId verification failed in "
            f"{path}: found {values}, expected only {APPLICATION_ID!r}"
        )
    print(
        f"android_patch: applicationId pinned and verified: "
        f"{APPLICATION_ID} ({path.name}, {len(values)} assignment(s))"
    )



# L68: GenTech launcher icon + splash. One geometry everywhere:
# copper «G» (arc with a right-side gap + crossbar) on warm
# graphite -- the same mark as lib/widgets/gentech_logo.dart on
# the home screen. Rendered here because android/ is generated
# in CI and no binary assets live in the repo.
LOGO_BG = (0x1B, 0x1A, 0x19)       # warm charcoal (SPLASH_BG)
LOGO_TILE = (0x24, 0x23, 0x21)     # graphite tile
LOGO_COPPER = (0xD9, 0x9A, 0x6C)   # copper accent

LOGO_FOREGROUND_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- Patched by tools/android_patch.py (L68): GenTech G mark. -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path
        android:pathData="M78,37.8 A29,29 0 1,0 78,70.2"
        android:strokeWidth="9.2"
        android:strokeColor="#D99A6C"
        android:strokeLineCap="round"/>
    <path
        android:pathData="M54,54 L84.2,54"
        android:strokeWidth="9.2"
        android:strokeColor="#D99A6C"
        android:strokeLineCap="round"/>
</vector>
"""

ADAPTIVE_ICON_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- Patched by tools/android_patch.py (L68): GenTech icon. -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/gentech_icon_bg"/>
    <foreground android:drawable="@drawable/gentech_logo_foreground"/>
</adaptive-icon>
"""

ICON_COLORS_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- Patched by tools/android_patch.py (L68). -->
<resources>
    <color name="gentech_icon_bg">#1B1A19</color>
</resources>
"""

LAUNCH_BACKGROUND_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- Patched by tools/android_patch.py (L68): splash = graphite
     background + GenTech G mark centered, no template icon. -->
<layer-list xmlns:android="http://schemas.android.com/apk/res/android">
    <item android:drawable="@color/gentech_icon_bg"/>
    <item>
        <bitmap
            android:src="@drawable/gentech_logo"
            android:gravity="center"/>
    </item>
</layer-list>
"""

# Legacy launcher PNG sizes per density bucket.
MIPMAP_SIZES = {
    "mipmap-mdpi": 48,
    "mipmap-hdpi": 72,
    "mipmap-xhdpi": 96,
    "mipmap-xxhdpi": 144,
    "mipmap-xxxhdpi": 192,
}


def _logo_pixel(x, y, size, tile):
    """RGBA at (x, y): graphite tile (rounded) + copper G.

    Analytic distance to the arc (gap on the right between
    -34 and +34 degrees) and to the crossbar segment, with a
    1px smooth edge. tile=False renders the mark alone on
    transparency (splash bitmap)."""
    u = (x + 0.5) / size
    v = (y + 0.5) / size
    # Background / tile with rounded corners.
    if tile:
        r = 0.24
        dx = max(abs(u - 0.5) - (0.5 - r), 0.0)
        dy = max(abs(v - 0.5) - (0.5 - r), 0.0)
        corner = math.hypot(dx, dy) - r
        alpha = min(max(0.5 - corner * size, 0.0), 1.0)
        if alpha <= 0:
            return (0, 0, 0, 0)
        base = LOGO_TILE
        base_a = alpha
    else:
        base = (0, 0, 0)
        base_a = 0.0
    # G mark geometry (fractions of size, as in gentech_logo.dart).
    cx = cy = 0.5
    radius = 0.27
    half_stroke = 0.085 / 2
    px, py = u - cx, v - cy
    dist_center = math.hypot(px, py)
    angle = math.degrees(math.atan2(-py, px))  # 0 = right, CCW
    if abs(angle) >= 34:
        d_arc = abs(dist_center - radius)
    else:
        # Inside the gap: distance to the nearer arc endpoint.
        ex = radius * math.cos(math.radians(34))
        ey = radius * math.sin(math.radians(34))
        d_arc = min(
            math.hypot(px - ex, py + ey),
            math.hypot(px - ex, py - ey),
        )
    # Crossbar segment from center to x = cx + radius * 1.04.
    bar_x1 = radius * 1.04
    t = min(max(px, 0.0), bar_x1)
    d_bar = math.hypot(px - t, py)
    d = min(d_arc, d_bar) - half_stroke
    cover = min(max(0.5 - d * size, 0.0), 1.0)
    if cover <= 0:
        return (*base, round(base_a * 255))
    out_a = cover + base_a * (1 - cover)
    rgb = tuple(
        round((LOGO_COPPER[i] * cover + base[i] * base_a * (1 - cover))
              / out_a)
        for i in range(3)
    )
    return (*rgb, round(out_a * 255))


def _write_png(path, size, tile):
    raw = bytearray()
    for y in range(size):
        raw.append(0)  # filter: none
        for x in range(size):
            raw.extend(_logo_pixel(x, y, size, tile))

    def chunk(tag, data):
        body = tag + data
        return (struct.pack(">I", len(data)) + body
                + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF))

    png = (b"\x89PNG\r\n\x1a\n"
           + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size,
                                        8, 6, 0, 0, 0))
           + chunk(b"IDAT", zlib.compress(bytes(raw), 9))
           + chunk(b"IEND", b""))
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(png)


def patch_launcher_icon(root=None) -> None:
    """Replace the template launcher icon and splash with the
    GenTech G mark. Raises on any problem: silently shipping
    the green Android / Flutter template icon is the failure
    this prevents (Tedd, 2026-12-31). applicationId and signing
    are untouched, so in-place updates keep working."""
    base = ROOT if root is None else Path(root)
    res = base / "android" / "app" / "src" / "main" / "res"
    if not res.is_dir():
        raise FileNotFoundError(
            f"android_patch: {res} not found, cannot install "
            "the GenTech launcher icon"
        )
    # Adaptive icon (API 26+) + vector foreground + bg color.
    anydpi = res / "mipmap-anydpi-v26"
    anydpi.mkdir(parents=True, exist_ok=True)
    (anydpi / "ic_launcher.xml").write_text(
        ADAPTIVE_ICON_XML, encoding="utf-8")
    (anydpi / "ic_launcher_round.xml").write_text(
        ADAPTIVE_ICON_XML, encoding="utf-8")
    drawable = res / "drawable"
    drawable.mkdir(parents=True, exist_ok=True)
    (drawable / "gentech_logo_foreground.xml").write_text(
        LOGO_FOREGROUND_XML, encoding="utf-8")
    (drawable / "gentech_splash_icon.xml").write_text(
        LOGO_FOREGROUND_XML, encoding="utf-8")
    (drawable / "launch_background.xml").write_text(
        LAUNCH_BACKGROUND_XML, encoding="utf-8")
    # Splash bitmap (mark on transparency) for launch_background.
    _write_png(drawable / "gentech_logo.png", 384, tile=False)
    values = res / "values"
    values.mkdir(parents=True, exist_ok=True)
    (values / "gentech_icon_colors.xml").write_text(
        ICON_COLORS_XML, encoding="utf-8")
    # Legacy PNG icons for pre-adaptive launchers: overwrite
    # every generated density so no template icon survives.
    for bucket, size in MIPMAP_SIZES.items():
        _write_png(res / bucket / "ic_launcher.png", size, tile=True)
        _write_png(res / bucket / "ic_launcher_round.png", size,
                   tile=True)
    # Manifest: icon + roundIcon point at our mipmap (the
    # template already sets android:icon; pin both).
    manifest = (base / "android" / "app" / "src" / "main"
                / "AndroidManifest.xml")
    if not manifest.exists():
        raise FileNotFoundError(
            f"android_patch: {manifest} not found, cannot pin "
            "the launcher icon"
        )
    text = manifest.read_text(encoding="utf-8")
    text = re.sub(r'\s+android:roundIcon="[^"]*"', "", text)
    if 'android:icon="' in text:
        text = re.sub(
            r'android:icon="[^"]*"',
            'android:icon="@mipmap/ic_launcher" '
            'android:roundIcon="@mipmap/ic_launcher_round"',
            text, count=1)
    else:
        match = re.search(r"<application\b", text)
        if not match:
            raise ValueError(
                "android_patch: <application> not found in "
                "manifest, cannot pin the launcher icon")
        text = (text[:match.end()]
                + ' android:icon="@mipmap/ic_launcher"'
                  ' android:roundIcon="@mipmap/ic_launcher_round"'
                + text[match.end():])
    manifest.write_text(text, encoding="utf-8")
    print("android_patch: GenTech launcher icon + splash installed "
          "(adaptive + legacy PNG + launch_background)")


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



# L49-A / L50: backup / data-extraction rules. Secrets live encrypted
# with an Android Keystore key (gentech_secure_secrets.xml holds only
# ciphertext); the key never leaves the device, and the ciphertext
# must not either, so that one file is excluded everywhere.
# FlutterSharedPreferences.xml (chats, settings, documents) is NOT
# excluded: Tedd decided 2026-12-27 that chats and settings restore
# from cloud backup / transfer to a new phone, while keys and OAuth
# tokens do not and connections are made again after a restore.
# That is safe only because no plain secret remains in that file:
# at startup the app eagerly migrates every legacy plain secret
# (settings, presets, provider, tools, MCP, active jobs, OAuth
# tokens) into the Keystore and scrubs the plain copy even if the
# Keystore write cannot be verified (the value then lives only in
# process memory). Android rules exclude whole files, not keys, so
# this scrub is what keeps secrets out of the backup.
BACKUP_RULES_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- Patched by tools/android_patch.py (L49-A): secrets never leave
     the device in a backup. -->
<full-backup-content>
    <exclude domain="sharedpref" path="gentech_secure_secrets.xml"/>
</full-backup-content>
"""

DATA_EXTRACTION_RULES_XML = """<?xml version="1.0" encoding="utf-8"?>
<!-- Patched by tools/android_patch.py (L49-A): secrets never leave
     the device in cloud backup or device-to-device transfer. -->
<data-extraction-rules>
    <cloud-backup>
        <exclude domain="sharedpref" path="gentech_secure_secrets.xml"/>
    </cloud-backup>
    <device-transfer>
        <exclude domain="sharedpref" path="gentech_secure_secrets.xml"/>
    </device-transfer>
</data-extraction-rules>
"""


def patch_backup_rules() -> None:
    """Exclude secret-bearing files from Android Backup/transfer.

    Raises on any problem: silently shipping a build whose backup
    can carry secrets off the device is the failure this prevents.
    Does not touch applicationId or signing.
    """
    res_xml = ROOT / "android" / "app" / "src" / "main" / "res" / "xml"
    res_xml.mkdir(parents=True, exist_ok=True)
    (res_xml / "backup_rules.xml").write_text(BACKUP_RULES_XML, encoding="utf-8")
    (res_xml / "data_extraction_rules.xml").write_text(
        DATA_EXTRACTION_RULES_XML, encoding="utf-8"
    )
    manifest = ROOT / "android" / "app" / "src" / "main" / "AndroidManifest.xml"
    if not manifest.exists():
        raise FileNotFoundError(
            f"android_patch: {manifest} not found, cannot wire backup rules"
        )
    text = manifest.read_text(encoding="utf-8")
    # Replace any existing attributes so re-runs stay idempotent and a
    # template default cannot point elsewhere.
    text = re.sub(r'\s+android:fullBackupContent="[^"]*"', "", text)
    text = re.sub(r'\s+android:dataExtractionRules="[^"]*"', "", text)
    text = re.sub(r'\s+android:allowBackup="[^"]*"', "", text)
    match = re.search(r"<application\b", text)
    if not match:
        raise ValueError(
            "android_patch: <application> not found in manifest, "
            "cannot wire backup rules"
        )
    attrs = (
        ' android:allowBackup="true"'
        ' android:fullBackupContent="@xml/backup_rules"'
        ' android:dataExtractionRules="@xml/data_extraction_rules"'
    )
    text = text[: match.end()] + attrs + text[match.end() :]
    manifest.write_text(text, encoding="utf-8")
    print(
        "android_patch: backup rules wired (secure secrets excluded "
        "from backup/transfer; chats/settings restore)"
    )


APK_VERIFICATION_BLOCK = """
// Patched by tools/android_patch.py (L49): verify the release APK
// itself in CI — applicationId, versionCode growth and signing
// fingerprint against the restored keystore. Fail-closed: a
// mismatch fails assembleRelease instead of shipping a build that
// cannot update in place.
val gentechVerifyReleaseApk = tasks.register("verifyGentechReleaseApk") {
    doLast {
        val apk = layout.buildDirectory
            .file("outputs/apk/release/app-release.apk").get().asFile
        if (!apk.isFile) error("L49 verify: release APK not found: $apk")
        val sdkDir = android.sdkDirectory
        val buildTools = File(sdkDir, "build-tools").listFiles()
            ?.filter { it.isDirectory }
            ?.maxByOrNull { it.name }
            ?: error("L49 verify: Android build-tools not found")
        fun tool(name: String): File {
            val f = File(buildTools, name)
            if (!f.canExecute()) error("L49 verify: $name not executable: $f")
            return f
        }
        fun run(vararg cmd: String, env: Map<String, String> = emptyMap()): String {
            val pb = ProcessBuilder(*cmd).redirectErrorStream(true)
            pb.environment().putAll(env)
            val proc = pb.start()
            val out = proc.inputStream.bufferedReader().readText()
            val code = proc.waitFor()
            if (code != 0) error("L49 verify: ${cmd[0]} failed ($code): $out")
            return out
        }
        val badging = run(tool("aapt2").absolutePath, "dump", "badging", apk.absolutePath)
        val pkg = Regex("package: name='([^']+)' versionCode='(\\\\d+)'")
            .find(badging) ?: error("L49 verify: cannot parse aapt2 badging")
        if (pkg.groupValues[1] != "app.gentech.gentech_chat") {
            error("L49 verify: applicationId ${pkg.groupValues[1]} != app.gentech.gentech_chat")
        }
        val versionCode = pkg.groupValues[2].toInt()
        val runNumber = System.getenv("GITHUB_RUN_NUMBER")?.toIntOrNull()
        if (versionCode <= 1054) {
            error("L49 verify: versionCode $versionCode must exceed 1054")
        }
        if (runNumber != null && versionCode != runNumber) {
            error("L49 verify: versionCode $versionCode != run_number $runNumber")
        }
        val certs = run(
            tool("apksigner").absolutePath, "verify", "--verbose",
            "--print-certs", apk.absolutePath,
        )
        fun norm(v: String) = v.replace(":", "").lowercase()
        val apkPrints = Regex("certificate SHA-256 digest: ([0-9a-fA-F:]+)")
            .findAll(certs).map { norm(it.groupValues[1]) }.toSet()
        if (apkPrints.size != 1) {
            error("L49 verify: expected one signer, got $apkPrints")
        }
        val storeFile = file(keystoreProperties["storeFile"] as String)
        val keytoolOut = run(
            "keytool", "-list", "-v",
            "-keystore", storeFile.absolutePath,
            "-alias", keystoreProperties["keyAlias"] as String,
            "-storepass:env", "GENTECH_KEYSTORE_PASSWORD",
            env = mapOf(
                "GENTECH_KEYSTORE_PASSWORD" to
                    (keystoreProperties["storePassword"] as String),
            ),
        )
        val keyPrint = Regex("SHA256: ([0-9A-Fa-f:]+)").find(keytoolOut)
            ?.groupValues?.get(1)?.let { norm(it) }
            ?: error("L49 verify: cannot parse keytool fingerprint")
        if (apkPrints.single() != keyPrint) {
            error("L49 verify: APK signer does not match release keystore")
        }
        println(
            "L49 verify: APK ok id=${pkg.groupValues[1]} " +
                "versionCode=$versionCode signer matches keystore",
        )
    }
}
tasks.matching { it.name == "assembleRelease" }.configureEach {
    finalizedBy(gentechVerifyReleaseApk)
}
"""


def patch_apk_verification() -> None:
    """Wire release APK verification into Gradle, fail-closed."""
    path = ROOT / "android" / "app" / "build.gradle.kts"
    if not path.exists():
        raise FileNotFoundError(
            f"android_patch: {path} not found, cannot wire APK verification"
        )
    text = path.read_text(encoding="utf-8")
    if "verifyGentechReleaseApk" in text:
        if text.count("verifyGentechReleaseApk") == 2:
            print("android_patch: APK verification already wired, skip")
            return
        raise ValueError(
            "android_patch: unexpected APK verification block already "
            "present, refusing to guess"
        )
    path.write_text(text.rstrip("\n") + "\n" + APK_VERIFICATION_BLOCK,
                    encoding="utf-8")
    print("android_patch: release APK verification wired into Gradle")


def main() -> None:
    # Not cosmetic, fail fast: a different applicationId breaks
    # in-place updates, so it is pinned and verified before any
    # other step and is never swallowed by the cosmetic handler.
    patch_application_id()
    patch_signing()  # not cosmetic: failure must fail the build
    patch_proguard()  # not cosmetic either: R8 fails without it
    patch_abi_filters()  # not cosmetic: no silent universal APK
    patch_abi_packaging()  # not cosmetic: Flutter overrides abiFilters
    patch_manifest()  # not cosmetic: L42 generation foreground service
    patch_backup_rules()  # not cosmetic: L49-A secrets stay off backups
    patch_apk_verification()  # not cosmetic: L49 APK id/version/signer
    patch_launcher_icon()  # not cosmetic: L68 no template icon/splash
    try:
        patch_styles()
    except Exception as exc:  # cosmetics never fail the build
        print(f"android_patch: patch_styles skipped: {exc}", file=sys.stderr)
    print("android_patch: done")


if __name__ == "__main__":
    try:
        main()
    except Exception as exc:
        print(f"android_patch: error: {exc}", file=sys.stderr)
        sys.exit(1)
