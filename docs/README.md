# Drum documentation

For the current app, start with [Build and run](../README.md#build-and-run) or [Using Drum](../README.md#using-drum). The [product specification](../drum-spec.md) describes the implementation and separates it from the [acceptance checks still open](../drum-spec.md#8-phases-and-gates).

## Guides

| Topic | Where to look |
| --- | --- |
| Working on Drum | [Contributing and local checks](../CONTRIBUTING.md) · [Implementation rules](../CLAUDE.md) |
| Handling terminal output | [Clipboard, paste, links, images and private reporting](../SECURITY.md) |
| Customising Drum | [Appearance and profiles](../README.md#appearance-and-profiles) · [Sound, previews and Dock bells](sound.md) |
| Rendering | [Current capture path and CPU measurements](performance.md#fourth-pass--programs-such-as-btop-2026-12-30) · [Repeatable benchmark](performance-benchmark.md) |
| Distribution | [Developer ID signing and notarization](distribution.md) · [Credits](../CREDITS.md) · [Third-party notices](../THIRD_PARTY_NOTICES.md) |

## Reading the dated records

These are snapshots, not a second set of product requirements. In particular, old references to one window, SwiftTerm 1.20.0, test counts and previous capture buffers describe the builds used at the time.

- **Rendering:** [Phase 1](phase-1-findings.md) explains why the input view sits outside the shaders. The [October storage experiment](bitmap-storage-followup-20261005.md) was reverted. The later [December implementation](performance.md#fourth-pass--programs-such-as-btop-2026-12-30) uses shared pixel buffers and releases spare storage for hidden terminals.
- **Display evidence:** [Visual checklist](visual-acceptance-20261005.md), [pointer mapping](pointer-mapping-20261005.md), [display-link cadence](display-cadence-20261005.md), [presentation workflow](performance-presentation-20261005.md) and [trace probe](presentation-probe-followup-20261005.md). The [retained measurements](benchmarks/) are not proof of sustained 60 fps on the physical panel.
- **Interaction:** [Accessibility](accessibility-20261005.md), [input methods](input-method-20261005.md) and [Reduce Motion](reduced-motion-followup-20261005.md) distinguish automated coverage from live checks.
- **Build and publication:** [AppIntents investigation](build-warning-investigation-20261005.md) and [follow-up](build-warning-followup-20261005.md) record tooling warnings. [Source publication](open-source-preparation-20261005.md) did not publish a signed app.
- **Design history:** [Original kickoff](history/drum-kickoff-2026-09-10.md), [October review](../lift-up-plan-20261005.md), [retro terminal comparison](cool-retro-term-comparison-20261005.md) and [feature implementation](retro-features-burndown-20261005.md). The proposals aren't a roadmap. Profiles, colour preservation, font zoom and native tabs are now in the app.
