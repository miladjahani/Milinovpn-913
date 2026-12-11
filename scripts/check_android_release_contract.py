#!/usr/bin/env python3
"""Static release-contract checks for Android VPN and exported components."""
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
ANDROID = ROOT / "android"
ANDROID_NS = "{http://schemas.android.com/apk/res/android}"
TOOLS_NS = "{http://schemas.android.com/tools}"
errors: list[str] = []


def require(condition: bool, message: str) -> None:
    if not condition:
        errors.append(message)


def parse(path: Path):
    try:
        return ET.parse(path).getroot()
    except (OSError, ET.ParseError) as exc:
        errors.append(f"Cannot parse {path.relative_to(ROOT)}: {exc}")
        return None


manifest_path = ANDROID / "app/src/main/AndroidManifest.xml"
manifest = parse(manifest_path)
if manifest is not None:
    permissions = {node.get(ANDROID_NS + "name") for node in manifest.findall("uses-permission")}
    require("android.permission.INTERNET" in permissions, "INTERNET permission is missing")
    require("android.permission.FOREGROUND_SERVICE" in permissions, "FOREGROUND_SERVICE permission is missing")
    require("android.permission.FOREGROUND_SERVICE_SPECIAL_USE" in permissions,
            "FOREGROUND_SERVICE_SPECIAL_USE permission is missing")

    application = manifest.find("application")
    require(application is not None, "application element is missing")
    if application is not None:
        for service_name in (".MiliVpnService", ".MihomoVpnService"):
            service = next((item for item in application.findall("service")
                            if item.get(ANDROID_NS + "name") == service_name), None)
            require(service is not None, f"{service_name} is not declared")
            if service is None:
                continue
            require(service.get(ANDROID_NS + "exported") == "false",
                    f"{service_name} must not be exported")
            require(service.get(ANDROID_NS + "permission") == "android.permission.BIND_VPN_SERVICE",
                    f"{service_name} must require BIND_VPN_SERVICE")
            actions = {action.get(ANDROID_NS + "name")
                       for intent in service.findall("intent-filter")
                       for action in intent.findall("action")}
            require("android.net.VpnService" in actions,
                    f"{service_name} is missing android.net.VpnService action")

        provider = next((item for item in application.findall("provider")
                         if item.get(ANDROID_NS + "name") == "androidx.core.content.FileProvider"), None)
        require(provider is not None, "FileProvider is missing")
        if provider is not None:
            require(provider.get(ANDROID_NS + "exported") == "false",
                    "FileProvider must not be exported")
            require(provider.get(ANDROID_NS + "grantUriPermissions") == "true",
                    "FileProvider must grant URI permissions")

network_config = parse(ANDROID / "app/src/main/res/xml/network_security_config.xml")
if network_config is not None:
    domains = [node.text.strip() for node in network_config.iter("domain") if node.text]
    require(domains == ["127.0.0.1"],
            "Cleartext traffic must remain restricted to the 127.0.0.1 browser-dialer endpoint")
    configs = list(network_config.iter("domain-config"))
    require(bool(configs) and all(node.get("cleartextTrafficPermitted") == "true" for node in configs),
            "Expected explicit loopback-only cleartext domain config")

wrapper = (ANDROID / "gradle/wrapper/gradle-wrapper.properties")
if wrapper.exists():
    content = wrapper.read_text(encoding="utf-8")
    require("gradle-9.3.1-all.zip" in content, "Gradle wrapper distribution is not pinned to 9.3.1")
else:
    errors.append("Gradle wrapper properties are missing")

release_workflow = (ROOT / ".github/workflows/release.yml").read_text(encoding="utf-8")
require("scripts/prepare_android_gradle.sh" in release_workflow,
        "Release workflow does not bootstrap the Gradle wrapper")
# Flutter 3.47.7 pins NDK 28.2.13676358, while the ubuntu-latest image only ships
# 27.3/29/30. Gradle fails before packaging unless the release workflow installs it.
require("ndk=28.2.13676358" in release_workflow and '"ndk;$ndk"' in release_workflow,
        "Release workflow does not install Flutter's pinned Android NDK")
require(":app:testDebugUnitTest" in release_workflow,
        "Release workflow does not execute Android native unit tests")
require("KEYSTORE_BASE64" in release_workflow and "KEY_PASSWORD" in release_workflow,
        "Release workflow must require persistent signing secrets")

if errors:
    print("Android release contract: FAILED")
    for error in errors:
        print(f" - {error}")
    sys.exit(1)

print("Android release contract: PASS")
print(" - VPN services are private and protected by BIND_VPN_SERVICE")
print(" - FileProvider is non-exported and URI-grant-only")
print(" - Cleartext networking is limited to 127.0.0.1")
print(" - Gradle distribution and release native-test/signing gates are declared")
print(" - The release workflow installs the NDK version Flutter's Android build pins")
