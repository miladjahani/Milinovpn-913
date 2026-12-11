#!/usr/bin/env python3
"""Static regression audit for Android Mihomo VPN lifecycle and probe routing.

This intentionally checks source contracts only. It is not a substitute for an
Android build, instrumentation test, packet capture, or physical-device test.
"""
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
service_path = ROOT / "android/app/src/main/kotlin/com/miliconfig/vpn/MihomoVpnService.kt"
xray_service_path = ROOT / "android/app/src/main/kotlin/com/miliconfig/vpn/MiliVpnService.kt"
policy_path = ROOT / "android/app/src/main/kotlin/com/miliconfig/vpn/VpnLifecyclePolicy.kt"
core_path = ROOT / "android/app/src/main/kotlin/com/miliconfig/vpn/MihomoCore.kt"
errors: list[str] = []


def require(ok: bool, message: str) -> None:
    if not ok:
        errors.append(message)

service = service_path.read_text(encoding="utf-8")
xray_service = xray_service_path.read_text(encoding="utf-8")
policy = policy_path.read_text(encoding="utf-8")
core = core_path.read_text(encoding="utf-8")

# CONNECTED must be downstream of provider readiness and both directional probes.
start = service.find("private fun startVpn()")
end = service.find("private fun stopVpn(", start)
start_body = service[start:end]
ready_at = start_body.find("MihomoCore.awaitUsableProxyNodes(shouldCancel = { stopRequested })")
probe_at = start_body.find("verifyProxyTraffic()")
connected_at = start_body.find("MihomoStatus.setState(MihomoStatus.State.CONNECTED")
require(start >= 0 and end > start, "Could not isolate startVpn lifecycle body")
require(ready_at >= 0 and probe_at > ready_at and connected_at > probe_at,
        "Initial CONNECTED state must follow provider readiness and traffic probes")

# Network recovery must repeat the same fail-closed verification sequence.
recovery_start = service.find("private fun recoverAfterNetworkChange(")
recovery_end = service.find("private fun verifyProxyTraffic()", recovery_start)
recovery = service[recovery_start:recovery_end]
require("NetworkRecoveryPolicy.MAX_ATTEMPTS" in recovery,
        "Network recovery must use bounded retry policy")
require("timeoutMs = 12_000L" in recovery and "shouldCancel = { stopRequested }" in recovery,
        "Network recovery must wait for providers with cancellation support")
require("if (stopRequested) return" in start_body,
        "Initial provider wait must exit cleanly when the user stops the VPN")
require("MihomoWaitPolicy.shouldContinue" in core,
        "Provider readiness polling must honor its cancellation/deadline policy")

# Both services must avoid duplicate starts and must not drop a rapid STOP while
# their published state is still DISCONNECTED and a start is queued on the worker.
require("VpnLifecyclePolicy.shouldStart" in service and "VpnLifecyclePolicy.shouldStart" in xray_service,
        "Both VPN services must use the shared start-state guard")
require("VpnLifecyclePolicy.hasSessionToPreserve" in service and "VpnLifecyclePolicy.hasSessionToPreserve" in xray_service,
        "Both VPN services must suppress duplicate starts during transitions")
require("Always enqueue STOP" in service and "Always deliver STOP" in xray_service,
        "STOP must be dispatched even when published state is DISCONNECTED")
require("fun onRevoke()" in service and "stopRequested = true" in service,
        "Mihomo permission revocation must cancel pending startup")
require("fun onRevoke()" in xray_service and "ExitProcess.stop()" in xray_service,
        "Xray permission revocation must interrupt pending exit startup")
require("fun shouldStart" in policy and "fun hasSessionToPreserve" in policy,
        "Shared lifecycle policy must define start and transition guards")
require("commandGeneration" in service and "commandGeneration" in xray_service,
        "Both services must invalidate stale queued lifecycle commands")
require("isCurrentCommand" in service and "isCurrentCommand" in xray_service,
        "Both services must gate teardown/start effects on the newest command generation")
require("verifyProxyTraffic()" in recovery,
        "Network recovery must re-verify traffic before CONNECTED")
require("fail(\"Network changed" in recovery,
        "Exhausted network recovery must fail closed")

# The app is excluded from TUN, so probes must use the local proxy explicitly.
tun_start = service.find("private fun establishTun()")
tun_end = service.find("private fun registerNetworkMonitor()", tun_start)
tun = service[tun_start:tun_end]
probe_start = service.find("private fun verifyProxyTraffic()")
probe_end = service.find("private fun unregisterNetworkMonitor()", probe_start)
probe = service[probe_start:probe_end]
require("builder.addDisallowedApplication(packageName)" in tun,
        "App package exclusion from VPN changed; re-audit probe routing")
require("Proxy.Type.HTTP" in probe and 'InetSocketAddress("127.0.0.1", 7892)' in probe,
        "Health probes must use the explicit local Mihomo proxy")
require("openConnection(proxy)" in probe,
        "Health probe must not silently use DIRECT routing")
require("https://www.gstatic.com/generate_204" in probe and "https://speed.cloudflare.com/__up" in probe,
        "Both HTTPS download and upload probe endpoints must remain explicit")
require("MihomoCore.stopTun()" in service,
        "Service teardown must stop native TUN")
require("manager.unregisterNetworkCallback(callback)" in service,
        "Network callbacks must be unregistered during teardown")
require("Clash.stopTun()" in core and "finally" in core[core.find("fun stopTun()"):core.find("fun action(")],
        "Native TUN running flag must reset in a finally block")

if errors:
    print("VPN lifecycle source audit: FAILED")
    for error in errors:
        print(f" - {error}")
    sys.exit(1)

print("VPN lifecycle source audit: PASS")
print(" - CONNECTED is gated by provider readiness and GET/POST proxy probes")
print(" - network recovery is bounded and fail-closed")
print(" - health probes explicitly use the local proxy, with no DIRECT fallback")
print(" - native TUN and network callback teardown paths are present")
print(" - provider-readiness waits can be cancelled by an explicit stop request")
print(" - Xray and Mihomo use shared idempotent start guards and unconditional stop dispatch")
print(" - VPN permission revocation cancels startup and initiates serialized teardown")
print(" - command generations prevent stale queued work from overriding newer requests")
print("NOTE: static source checks do not prove runtime VPN routing or leak freedom")
