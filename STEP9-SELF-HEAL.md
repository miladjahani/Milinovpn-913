# MiliConfig v2.13.2 — Step 9: Bounded Mihomo Self-Healing

## Included

- A self-healing policy that only considers measured, healthy, non-policy exits.
- Automatic recovery is triggered after three consecutive degraded end-to-end quality samples.
- At most two alternate exits are attempted in one recovery cycle, ordered by measured delay.
- Each selected alternate is verified with the app-process HTTPS connectivity probe before it is accepted as recovered.
- If no alternate passes verification, the previous selection is restored where possible and the VPN is left running; the app reports degraded quality instead of claiming recovery.
- Recovery attempts are rate-limited with bounded exponential cooldown (30, 60, 120, 240, then 480 seconds).
- Recovery work is guarded against overlap and stale connection generations.

## Scope and limitations

This recovery path is attached to the Android Mihomo quality monitor, which is started in the Android Mihomo connect flow. It does not currently restart a crashed native core, perform desktop Mihomo recovery, or guarantee that every application/site is reachable. It does not switch subscription providers or rewrite subscription content. A health probe is an indicator, not a full traffic certification.

## Validation

The new policy unit tests cover candidate filtering/ranking, cooldown bounds, and recovery limits. Run `flutter test test/mihomo_self_heal_test.dart` and `flutter analyze` in a Flutter-enabled environment. Those Flutter commands were not run in the current build environment.
