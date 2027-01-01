---
title: Code Reads Like the Prose Around It
impact: HIGH
impactDescription: The next reader is a person, usually months later, often the author
tags: [quality, readability, naming]
paths: ["Sources/**/*.swift", "Tests/**/*.swift"]
---

## Code Reads Like the Prose Around It

**Impact: HIGH**

Names say what a thing is in the words the domain uses, the words the user
sees in the app: `proposedName`, `willRename`, `actionableRenames`,
`forceUnique`, `hideExtension`, `isSameFile`, `isExpandableDirectory`. A
call site then reads as a sentence. Short names are right where the convention
uses them (`ns` for an `NSString`, `ext`, `i`) and wrong anywhere else. A
function does what its name says and nothing more; one that needs "and" in its
name is two. Nesting is shallow; the early `guard` says what a function
refuses. A trick that needs a comment to decode earns its place only when it is
necessary, and then the comment says why, as `RenameSequencer`'s on the order
of the moves does.

**Incorrect:**

```swift
func chk(_ n: String, _ i: FileItem, _ p: FileMetadataProvider) -> Bool {
    if n.lowercased() != i.originalName.lowercased() { if !p.fileExists(at: …) { /* … */ } }
    return true
}
```

**Correct:**

```swift
/// On disk the new name may still be this same file, its case changed.
var isSameFile: Bool { destinationKey == sourceKey }

// Each name is asked about once, and only if a row wants it.
if !row.isSameFile, provider.fileExists(atPath: row.path) { … }
```
