## What changed

## Why

## Checklist
- [ ] `./scripts/verify_swift.sh` passes
- [ ] Module boundaries intact (`KeepersCore` is Foundation-only; only `KeepersPhotoKit` imports Photos/AppKit)
- [ ] No real library data or golden fixture added
- [ ] UX still follows `docs/intent/keepers-ux.md` (no metadata in UI, kept by default, no auto-ranking)
