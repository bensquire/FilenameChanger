---
title: Small, With No Dependencies
impact: MEDIUM
impactDescription: The app is about 1 MB on disk; growth is a signal
tags: [native, macos, bundle, dependencies, size]
paths: ["Package.swift", "bundle.sh", "scripts/**", "icon/**"]
---

## Small, With No Dependencies

**Impact: MEDIUM**

`FilenameChanger.app` is 1,044 KB on disk (`du -sk`): the executable 972 KB
(995,552 bytes), the icon 40 KB (40,897 bytes, quantised and repacked) and
the Shortcuts metadata 20 KB. That is the stripped `-Osize` release build of
1 January 2027, Developer ID signed, with chains, Smart Name and the Shortcuts
actions. The fixes in 0.1.1 added 72 KB to the executable. Chains and Smart Name's filing added 68 KB to the executable (768 KB
before), App Intents 64 KB more; before Smart Name it was 716 KB, with a
634 KB executable. `Package.swift` has no
dependencies. The rename engine, the move sequencing, the wildcard translation,
the persistence and Smart Name's reader are this package's own code over
Foundation, ImageIO, AppKit, SwiftUI, Quick Look, PDFKit, Vision and Foundation
Models, all already on every Mac. `bundle.sh` builds
with `-Osize` and strips the executable.

That is a consequence of using the system's features and a check on it: a
feature that arrives with a package, a framework or a second executable is a
sign the wrong path was taken. Check `du -sh FilenameChanger.app` after
`make bundle`; growth needs a reason.

**Incorrect:**

```swift
// Package.swift
dependencies: [.package(url: "https://github.com/…/SwiftExif", from: "1.0.0")]   // for what ImageIO reads
```

**Correct:**

```swift
import ImageIO   // CGImageSourceCopyPropertiesAtIndex, kCGImagePropertyExifDateTimeOriginal
```
