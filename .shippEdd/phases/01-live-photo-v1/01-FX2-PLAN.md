---
issue: "#26"
wave: 9
depends_on: []
target: master
fixes: 01-03
---

# Plan 01-FX2: Correct the PANA APP1 byte-equality premise in 01-03-PLAN.md and 01-CONTEXT.md

**Objective:** Close VERIFICATION gap 2 — 01-03 Task 2's acceptance "the MP4-lifted APP1 matches the camera-extracted JPG's APP1 (payload bytes equal; TIFF block identical)" has a false premise on real GF9 data: the camera writes its **video** EXIF into `moov/udta/PANA` (P1020803: 26110 B, DateTimeOriginal 2026:06:01 11:02:06), while its still-extraction JPG APP1 is a different, larger block (50590 B, 11:02:07) — `cmp` differs by construction. The verbatim-lift substance holds (splice == PANA byte-for-byte; Make/Model/exposure block match the camera's video EXIF) and is already proven live. CONTEXT decision 7's rationale ("byte-equivalent to the camera's own extractions") and the `## Facts` lines carry the same false premise and need the same correction. The fix is a planner/doc call per the verifier's smallest-fix note: restate the criterion and the CONTEXT facts as **"PANA lifted verbatim; matches the camera's VIDEO EXIF, not the still extraction"**. No source code changes — `src/exif.odin` / `src/save.odin` are correct; only the recorded bar was wrong.

## Tasks

<task>
<name>Task 1: Correct the byte-equality criterion in 01-03-PLAN.md</name>
<files>.planning/phases/01-live-photo-v1/01-03-PLAN.md</files>
<action>
Make exactly these four edits in `01-03-PLAN.md`. Do not reword anything else in the file.

1. Replace Task 2's `<verify>`:

```
<verify>exifdump on P1020803.MP4 prints a plausible APP1 (length in the tens of KB, payload starts `Exif\0\0`); the MP4-lifted APP1 matches the camera-extracted JPG's APP1 (payload bytes equal; TIFF block identical).</verify>
```

with:

```
<verify>exifdump on P1020803.MP4 prints a plausible APP1 (length in the tens of KB, payload starts `Exif\0\0`); the lifted APP1 is byte-for-byte the MP4's PANA video EXIF and matches the camera's VIDEO EXIF (Make/Model/exposure). Byte-equality with the camera's still-extracted JPG APP1 is NOT expected: GF9 writes video EXIF into PANA (measured 26110 B for P1020803) while the still extraction carries a larger APP1 (measured 50590 B) — see VERIFICATION.md gap 2.</verify>
```

2. Replace Task 2's third `<acceptance_criteria>` bullet:

```
- PANA APP1 payload is byte-equal to the camera-extracted JPG's APP1 payload for the P1020803 → P1030498 pair
```

with:

```
- PANA APP1 payload is lifted byte-verbatim (splice output == PANA lift, byte-for-byte) and matches the camera's video EXIF (Make=Panasonic, Model=DC-GF9, exposure block) — NOT byte-equal to the camera's still-extracted JPG APP1, which is a different block on real GF9 data (premise corrected; VERIFICATION.md gap 2)
```

3. In Task 3's second `<acceptance_criteria>` bullet, drop the false still-extraction clause — replace:

```
- a saved file passes `exiftool -Make -Model -DateTimeOriginal` with `Panasonic`, `DC-GF9`, and the DateTimeOriginal matching the source MP4's `creation_time` to the second (and matching the camera's own extraction JPG)
```

with:

```
- a saved file passes `exiftool -Make -Model -DateTimeOriginal` with `Panasonic`, `DC-GF9`, and the DateTimeOriginal matching the source MP4's `creation_time` (PANA video EXIF; the camera's still-extracted JPG APP1 is a different block and is not a byte-equality target — VERIFICATION.md gap 2)
```

4. In the plan-level `## Verification` checklist, replace:

```
- [ ] PANA APP1 from an MP4 is byte-equal to the camera's own extraction's APP1
```

with:

```
- [ ] PANA APP1 from an MP4 is lifted byte-verbatim and matches the camera's video EXIF (Make/Model/exposure); byte-equality with the camera's still-extraction APP1 is not expected on GF9 data
```

This plan writes plan files only — never STATE.md or ROADMAP.md, and no files under `src/`.
</action>
<verify>
```bash
cd .planning/phases/01-live-photo-v1
grep -q "payload bytes equal; TIFF block identical" 01-03-PLAN.md && echo STALE || echo OK
grep -q "byte-equal to the camera-extracted JPG's APP1 payload" 01-03-PLAN.md && echo STALE || echo OK
grep -q "byte-equal to the camera's own extraction's APP1" 01-03-PLAN.md && echo STALE || echo OK
grep -q "VIDEO EXIF" 01-03-PLAN.md && echo OK
grep -c "gap 2" 01-03-PLAN.md   # expect ≥ 2 (traceability to VERIFICATION.md)
```
</verify>
<acceptance_criteria>
- `01-03-PLAN.md` contains none of: `payload bytes equal; TIFF block identical`, `byte-equal to the camera-extracted JPG's APP1 payload`, `byte-equal to the camera's own extraction's APP1`
- `01-03-PLAN.md` Task 2 verify + acceptance criteria state the verbatim-lift / video-EXIF bar and cite VERIFICATION.md gap 2
- No file outside `.planning/phases/01-live-photo-v1/01-03-PLAN.md` is modified by this task
</acceptance_criteria>
</task>

<task>
<name>Task 2: Correct the false premises recorded in 01-CONTEXT.md (Facts + decision 7)</name>
<files>.planning/phases/01-live-photo-v1/01-CONTEXT.md</files>
<action>
Correct the two `## Facts` bullets and the decision-7 rationale, marking them as post-verification corrections so the original record stays auditable. Do not change any other row or bullet.

1. In `## Facts`, append a correction marker to the still-JPG bullet — after the sentence ending `…3504×2336 pixel dims.` add:

```
(Corrected post-verification: the still extraction's `DateTimeOriginal` can be ~1 s off from the MP4's `creation_time` — P1020803's video EXIF reads 11:02:06 while its still extraction reads 11:02:07.)
```

2. In `## Facts`, append a correction marker to the PANA bullet — after `…read the camera's own EXIF payload straight from the source file.` add:

```
(Corrected post-verification: PANA carries the camera's VIDEO EXIF — APP1 payload measured 26110 B for P1020803 — which is NOT byte-equal to the still-extracted JPG's APP1 (measured 50590 B). Make/Model/exposure match the camera's video EXIF; the app lifts PANA verbatim and that is the correct semantics.)
```

3. In the `## Decisions` table, decision 7's `Why` cell — replace:

```
byte-equivalent to the camera's own extractions — DateTimeOriginal, exposure block, everything
```

with:

```
byte-equivalent to the camera's own extractions — DateTimeOriginal, exposure block, everything (premise corrected post-verification: PANA is byte-equivalent to the camera's VIDEO EXIF, not to the still-extraction APP1 — VERIFICATION.md gap 2)
```

This task edits the CONTEXT record; it does not reopen any decision — the lift semantics shipped are unchanged, only the recorded equivalence claim is corrected.
</action>
<verify>
```bash
cd .planning/phases/01-live-photo-v1
grep -q "Corrected post-verification" 01-CONTEXT.md && echo OK
grep -q "NOT byte-equal to the still-extracted JPG's APP1" 01-CONTEXT.md && echo OK
grep -q "premise corrected post-verification" 01-CONTEXT.md && echo OK
grep -q "Skipped plans" 01-CONTEXT.md && echo OK   # deferral record untouched
```
</verify>
<acceptance_criteria>
- `01-CONTEXT.md` contains `Corrected post-verification` in both Facts bullets and `premise corrected post-verification` in decision 7's row
- The corrections cite the measured sizes (26110 B vs 50590 B) and VERIFICATION.md gap 2
- `## Skipped plans` and every other decision row are byte-unchanged (the Android deferral record is intact)
- No file outside `.planning/phases/01-live-photo-v1/01-CONTEXT.md` is modified by this task
</acceptance_criteria>
</task>

## Verification

Before declaring this plan complete:

- [ ] Both grep blocks above print `OK`; no stale byte-equality strings remain in either file
- [ ] The corrected criterion matches the evidence already recorded in `01-03-SUMMARY.md` (splice == PANA byte-for-byte; exiftool Panasonic/DC-GF9 verified live) — no re-run required to accept the shipped behavior
- [ ] `01-CONTEXT.md`'s `## Skipped plans` section and all other decisions are untouched
