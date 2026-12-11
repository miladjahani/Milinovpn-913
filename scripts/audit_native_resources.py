#!/usr/bin/env python3
"""Static source audit for native resource ownership and update-cache safety.

This checks cleanup contracts in source; it does not measure runtime memory,
CPU, battery, file-descriptor counts, or native heap behavior on a device.
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
errors: list[str] = []


def require(ok: bool, message: str) -> None:
    if not ok:
        errors.append(message)


def source(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8")

xray_service = source("android/app/src/main/kotlin/com/miliconfig/vpn/MiliVpnService.kt")
mihomo_service = source("android/app/src/main/kotlin/com/miliconfig/vpn/MihomoVpnService.kt")
activity = source("android/app/src/main/kotlin/com/miliconfig/vpn/MainActivity.kt")
core_manager = source("android/app/src/main/kotlin/com/miliconfig/vpn/CoreManager.kt")
exit_process = source("android/app/src/main/kotlin/com/miliconfig/vpn/ExitProcess.kt")
setup_tor = source("android/app/src/main/kotlin/com/miliconfig/vpn/SetupTor.kt")
browser = source("android/app/src/main/kotlin/com/miliconfig/vpn/BrowserDialer.kt")
updater = source("lib/services/update_installer.dart")

# Scheduled executors and callbacks must have explicit teardown paths.
xray_destroy = xray_service[xray_service.find("override fun onDestroy()") : xray_service.find("private fun startVpn()")]
require("shutdownCore()" in xray_destroy, "Xray service destroy must release core/TUN resources")
require("ticker.shutdownNow()" in xray_destroy and "verifier.shutdownNow()" in xray_destroy,
        "Xray scheduled executors must be stopped on service destruction")
require("tick?.cancel(false)" in xray_service and "verificationTimer?.cancel(false)" in xray_service,
        "Xray scheduled tasks must be cancelled during teardown")
require("unregisterNetworkMonitor()" in mihomo_service[mihomo_service.find("override fun onDestroy()") :],
        "Mihomo network callbacks must be unregistered on service destruction")
require("MihomoCore.stopTun()" in mihomo_service[mihomo_service.find("override fun onDestroy()") :],
        "Mihomo native TUN must be stopped on service destruction")
require("worker.shutdownNow()" in mihomo_service[mihomo_service.find("override fun onDestroy()") :],
        "Mihomo worker must be shut down on service destruction")

# Activity-scoped work/listeners must not outlive the Activity.
activity_destroy = activity[activity.find("override fun onDestroy()") :]
require("CoreManager.removeListener" in activity_destroy and "MihomoStatus.removeListener" in activity_destroy,
        "Activity state listeners must be detached on destroy")
require("scannerPoller.shutdownNow()" in activity_destroy and "background.shutdownNow()" in activity_destroy,
        "Activity background executors must cancel pending work on destroy")

# Child native processes and WebView have explicit stop/destroy paths.
require("destroyForcibly()" in exit_process and "waitFor(2, TimeUnit.SECONDS)" in exit_process,
        "Exit processes must have bounded graceful shutdown and force-stop fallback")
require("destroyForcibly()" in setup_tor and "waitFor(2, TimeUnit.SECONDS)" in setup_tor,
        "Setup Tor must have bounded graceful shutdown and force-stop fallback")
require("webView?.apply" in browser and "stopLoading()" in browser and "destroy()" in browser,
        "Browser dialer WebView must stop loading and be destroyed")

# One-shot native version probes must be bounded and must not leave child processes alive.
output_start = core_manager.find("private fun output(")
output_body = core_manager[output_start:]
require("waitFor(5, TimeUnit.SECONDS)" in output_body and "destroyForcibly()" in output_body,
        "Native version subprocess must have timeout and force-stop fallback")
require("64 * 1024" in output_body and "ByteArrayOutputStream" in output_body,
        "Native version output must be memory-bounded")

# Update downloads are transactional: preserve verified artifact until replacement validates.
require(".part" in updater and "finally" in updater and "partial.delete()" in updater,
        "Interrupted update downloads must remove temporary partial files")
require("_removeStalePartialFiles(dir)" in updater and "Duration(hours: 24)" in updater,
        "Abandoned partial downloads must be pruned after a bounded retention period")
require("await dir.delete(recursive: true)" not in updater,
        "Update download must not delete all previously downloaded artifacts")
require("await _verifyChecksum(partial" in updater and "_isZip(partial)" in updater,
        "Update must validate the temporary file before publishing the APK")
require("await partial.rename(file.path)" in updater,
        "Validated update must be committed only after all checks pass")

if errors:
    print("Native resource source audit: FAILED")
    for error in errors:
        print(f" - {error}")
    sys.exit(1)

print("Native resource source audit: PASS")
print(" - VPN executors, scheduled tasks, callbacks, and Activity listeners have teardown paths")
print(" - native child processes have bounded shutdown and force-stop fallbacks")
print(" - browser dialer WebView is explicitly stopped and destroyed")
print(" - native version probes have bounded runtime and output size")
print(" - update downloads use temporary files, prune stale partials, and preserve the prior APK until validation")
print("NOTE: static checks do not measure runtime memory, CPU, battery, or native heap behavior")
