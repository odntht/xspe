<!-- SPDX-License-Identifier: GPL-3.0-or-later -->

## Summary

<!-- Describe what changed and why. -->

## Verification

<!--
Paste the exact commands run and their observed results/counts (build, ctest, affected-tests.py, or tools/ci checks).
Example:
- `cmake --build build --target ctil kit` — exit 0
- `ctest --test-dir build -j12 -R '^(...)$' --output-on-failure` — 12/12 passed, 0 failed, 0 timeouts
-->

## Unverified / Skipped

<!-- List any skipped tests or unverified paths (e.g. hardware GPUs/consoles), or write `None.`. -->

## Sign-off checklist

Check every box (`- [x]`) before merge. Enforced by `.github/workflows/pr-contract.yml`.
If an item does not apply, check it and append `— N/A: <concrete reason>` (never bare `N/A`).

- [ ] **[build]** Affected targets build cleanly with no new warnings.
- [ ] **[tests]** Ran affected tests (`ctest` / `tools/ci` suites) with zero new failures and zero timeouts.
- [ ] **[goldens]** Updated and verified every affected golden file (and restored `XSPE_ACCEPT=OFF`).
- [ ] **[track]** PR uses a `[Phase 3]` / `[Track A..E]` / `[Phase 2]` title prefix and touches only its track's owned paths in `docs/plan.md` (or cites cross-track owner ack in `Summary`).
