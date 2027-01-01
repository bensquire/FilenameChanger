---
title: Fast Where It Counts, and Measured
impact: HIGH
impactDescription: The plan reruns on every keystroke over every file in the list; everything else is written for the reader
tags: [quality, performance, plan, keystroke, metadata]
paths: ["Sources/RenameKit/**/*.swift", "Sources/RenameApp/AppModel.swift", "Sources/RenameApp/ContentView.swift"]
---

## Fast Where It Counts, and Measured

**Impact: HIGH**

The cost is in one place: the live plan. `AppModel.plan` reruns
`RenameEngine.plan` on every change to a parameter, so every keystroke in a
Find field plans every file in the list. Measured on 1 January 2027, release
build: a Prepend plan takes 6 ms for 1,000 files and 60 ms for 10,000, most of
it asking the disk whether each new name is taken. The engine keeps that cost
down where it is decided:

- **Only the metadata a step uses is read** (`metadataFields`), once per file.
  For 1,000 photos, file dates take 8 ms and EXIF 220 ms. EXIF dates are then
  kept until the photo changes.
- **Every pass over the list is linear.** Collisions, Force Unique and the
  order of the moves each follow a row to the rows it affects, rather than
  going over the list again. Going over it again made renumbering 4,000 files
  take 3.9 s to put in order; it takes 5 ms.
- **Slow patterns have a limit.** A regular expression can take hours against
  one name, so the whole plan has 200 ms for slow matches
  (`MatchingAllowance`), and a row past it says so.
- **Patterns and formatters are built once.** `TextMatching` caches compiled
  regexes and `DateStamp` caches formatters, each in an `NSCache`.
- **The plan is kept until something it depends on changes.** Selecting a row
  renders the window again but plans nothing. The disk can change unseen, so
  `planAfresh()` has it looked at again: when the app comes forward, after a
  rename and before one.

The rename itself moves files in the same folder, which is a rename on the
volume, not a copy. It is not where the time goes.

Which code is hot is decided by measuring: `time` on a real folder, a plan over
1,000 files before and after. A comment on a fast path says what it cost before
and after. Prose code stays prose. A hot path does not do a per-row disk read
that a cheaper check could skip.

**Incorrect (a disk read per comparison; the whole list gone over for each row):**

```swift
sorted = items.sorted { date(of: $0) < date(of: $1) }   // n log n disk reads
for row in rows { row.isTaken = rows.contains { $0.target == row.target } }   // n × n
```

**Correct (each file read once; each name counted once):**

```swift
let dates = Dictionary(uniqueKeysWithValues: items.map { ($0.id, date(of: $0)) })
let claims = Dictionary(grouping: rows, by: \.target)
```
