# TODO

Work found by the 2.4.3 release review that is not yet done.

## Open

* [ ] **Locale text outside caller resolution** — two rule 13 sites remain whether or not Localize is present. `Unicode.String.icu_locale/1` builds the ICU locale id for the NIF by replacing `-` with `_`, and Localize has no function that gives a tag's ICU or POSIX id. `Unicode.String.Segment.locale_map/0`, `known_segmentation_locales/0`, `ancestors/1` and `segments/1` name and merge the CLDR segment files by splitting and rebuilding locale names at compile time.

* [ ] **`Unicode.Property.white_space?/1` raises on invalid UTF-8** — in the `unicode` library, `string_has_property?/2` raises `CaseClauseError` on a binary that is not valid UTF-8. `Unicode.String.Break.white_space?/1` checks `String.valid?/1` first so that trimming does not raise; the fix belongs in `unicode`, after which the check can go.

## Deferred

* [ ] **Locales as text without Localize** — deferred by the user on 2026-12-02. Without Localize there is no tag to compare, so `Unicode.String` resolves a caller's locale by text: the underscore-keyed `@casing_locale_map`, `@segmentation_locale_map` and `@dictionary_locale_map` in the no-Localize branch, `locale_candidates/2` turning an atom into a string, and `prefix_candidates/1` replacing `-` with `_` and splitting the name into prefixes. With Localize present the locale is validated and compared by resolved locale id.

## Done

* [x] **Invalid UTF-8 raises** — invalid bytes pass through: each is a segment of its own, and casing and folding leave it unchanged. 2026-12-02, v2.4.3.

* [x] **Locales as tags with Localize** — the caller's locale is validated and resolved through `Localize.Locale.fallback_chain/2`, and the data locales are keyed by the resolved locale id of their validated tags. 2026-12-02, v2.4.3.

* [x] **OTP 26** — the code uses no OTP 27-only API, so the CI matrix gains OTP 26 rows for Elixir 1.17 to 1.19 and the README floor is OTP 26. 2026-12-02, v2.4.3.
