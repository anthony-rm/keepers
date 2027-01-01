# Keepers — VoiceOver and spoken-surface pass (2027-01-01)

Scope: what VoiceOver actually receives in the review stream, preview and
inspector tiles, and the review-surface tooltips. Found with a real
accessibility-tree dump of the demo app (AX attributes on buttons, groups,
custom actions) and a check of every label/help literal against the five
locale files.

## What was wrong

- **Spoken strings built in Swift stayed English.** `PhotoTileView`'s label,
  hint and tooltip were composed from raw English pieces (`"Photo"`,
  `"Live Photo"`, `"Marked for deletion"`, hint sentences) and passed to
  SwiftUI as `String`, so no locale lookup happened. The preview's label, the
  group card's Finish/Unfinish label and tooltip, the restore banner and the
  empty state had the same shape.
- **Protected words were English visually too.** The Favorite / Edited /
  Hidden pill in the review and preview rendered the raw key (`Text(label)`).
- **Every tile advertised "Allow deletion".** The custom accessibility action
  was attached unconditionally, including on photos with no protection and on
  already-unlocked photos, so VoiceOver offered a meaningless action
  everywhere.
- **Missing keys across all locales (30 keys, 150 strings):** Finish/Unfinish group
  labels and tooltips, "Stop scanning", "Group of %d photos", the commit
  button's tooltip, grouping-slider and group-order labels in Parameters, the
  iCloud/retry tile placeholders, and every newly-spoken tile sentence.

## What changed

- Every dynamically built spoken label, hint and tooltip in the review
  surface, preview, inspector tile, onboarding sample, restore banner and
  empty state goes through `localized(...)`. Literal SwiftUI strings were
  already localized; ternaries and helper-built strings are now explicit.
- Protected pills render `localized(label)`; the composed spoken labels
  localize each part and join them.
- Tile custom actions are built with `accessibilityActions`: Keep Only This
  and Preview always, Allow deletion only when the photo is protected and not
  yet unlocked. The default action stays mark/keep.
- 30 keys added to all five locales (fr, de, es, ja, zh-Hans): 380 keys each,
  parity verified by `verify_swift.sh`.
- `Parameters` override-slider tooltips resolve their literal keys through
  `localized(...)` instead of passing a `String` to `.help`.

## Verification

- AX tree of `--demo` (French system): tiles speak « Photo, Favori » /
  « Photo Live » / « Marque cette photo pour suppression ; double-cliquez pour
  l'aperçu »; groups speak « Groupe de N photos »; the Finish control speaks
  « Terminer le groupe ». Plain tiles expose only Aperçu and Ne garder que
  celle-ci; the Favori and Modifiée tiles also expose Autoriser la suppression.
- AX tree of `--demo-preview`: toolbar labels and the photo label/hint are
  French; « 1 sur 2 » unchanged.
- `./scripts/verify_swift.sh`: parity ok (5 locales, 380 keys), 310 tests in
  36 suites.

Not covered here: VoiceOver rotor/reading order inside the masonry columns
(the AX tree exposes the two columns as sibling provider groups in stream
order), and real speech-rate testing.
