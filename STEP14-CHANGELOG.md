# Step 14 change log

- Added a static VPN lifecycle/routing regression audit script.
- Wired the audit into pull-request CI and the Android release workflow.
- Confirmed the source-level ordering of provider readiness, explicit local-proxy GET/POST probes, and CONNECTED state transitions.
- Confirmed bounded network recovery, fail-closed recovery exhaustion, native TUN teardown, and callback unregistration contracts.
- Added an independent audit report with validation results and remaining runtime release blockers.
- No app version bump; no production-readiness claim.
