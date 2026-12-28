## Summary

<!-- What changed and why. Keep it focused and note any breaking defaults. -->

## Verification

<!-- Exact commands run and results. -->
- [ ] `pwsh -NoProfile -Command "Invoke-Pester -Path ./tests -CI"`
- [ ] `node --test "tests/portal/*.test.mjs"`
- [ ] `node scripts/sync-disclaimer.mjs --check`

## Checklist

- [ ] Read-only guarantee preserved (no mutating cloud calls or write scopes).
- [ ] Public-safe only: no secrets, tenant/subscription/object IDs, domains, emails, IP addresses, or employer/customer data.
- [ ] American English and no box-drawing mojibake.
- [ ] Reference docs updated if any root script parameters or help changed.
- [ ] Knowledge-base link added below (`KB: <link>`) or explained (`No KB entry: <reason>`).

## Knowledge base / Changelog

No KB entry: <!-- replace with KB: <link> or reason -->
Changelog: <!-- one-line summary for CHANGELOG.md, or omit -->
