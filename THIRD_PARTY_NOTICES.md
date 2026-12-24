# Third-party notices

## FLINT, MPFR and GMP

The calculator computes with [FLINT](https://flintlib.org) (including Arb, its ball
arithmetic), [MPFR](https://www.mpfr.org) and [GMP](https://gmplib.org), linked statically
into the app.

- FLINT 3.6.0 — Copyright the FLINT authors (see its `AUTHORS` file). GNU Lesser General
  Public License, version 3 or later.
- GNU MPFR 4.2.2 — Copyright 2000-2025 Free Software Foundation, Inc. GNU Lesser General
  Public License, version 3 or later.
- GNU MP 6.3.0 — Copyright 1991-2023 Free Software Foundation, Inc. GNU Lesser General Public
  License, version 3, or GNU General Public License, version 2 (or later versions of either).

The licence texts are in [licenses/](licenses): `LGPL-3.0.txt`, `GPL-3.0.txt` (which the LGPL
extends) and `GPL-2.0.txt`. Each release attaches the exact source archives these were built
from, and [scripts/build-flint.sh](scripts/build-flint.sh) builds them; SwiftCast's own source
is public, so you can rebuild the app against modified versions of these libraries.

## SQLiteData and dependencies

SwiftCast uses [SQLiteData](https://github.com/pointfreeco/sqlite-data) for local storage.
The following packages are distributed under the MIT license.

- GRDB.swift — Copyright (C) 2015-2025 Gwendal Roué
- combine-schedulers — Copyright (c) 2020 Point-Free, Inc.
- sqlite-data — Copyright (c) 2025 Point-Free, Inc.
- swift-clocks — Copyright (c) 2022 Point-Free
- swift-concurrency-extras — Copyright (c) 2023 Point-Free
- swift-custom-dump — Copyright (c) 2021 Point-Free, Inc.
- swift-dependencies — Copyright (c) 2022 Point-Free, Inc.
- swift-identified-collections — Copyright (c) 2021 Point-Free, Inc.
- swift-issue-reporting — Copyright (c) 2021 Point-Free, Inc.
- swift-perception — Copyright (c) 2023 Point-Free
- swift-sharing — Copyright (c) 2024 Point-Free, Inc.
- swift-structured-queries — Copyright (c) 2025 Point-Free, Inc.

```
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

[Swift Collections](https://github.com/apple/swift-collections) is distributed under the
[Apache License 2.0 with the Swift runtime library exception](https://github.com/apple/swift-collections/blob/1.7.7/LICENSE.txt).

## ClearBar

The Menu Bar Apps feature learns from [ClearBar](https://github.com/limingming66/clear-bar)
by Marco Lee, which worked out where macOS 27 keeps the menu bar's list of apps and how to
change it without Accessibility or Screen Recording access.
`Sources/MenuBarPlugin/ControlCenterMenuBarList.swift` is adapted from ClearBar's
`ClearBar/Core/ControlCenterBridge.swift` (including its MenuBarAgent restart), and the way `MenuBarPlugin` names each app follows
ClearBar's.

```
MIT License

Copyright (c) 2026 Marco Lee

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Unicode emoji data and CLDR

The Emoji feature's list of emoji, their order and groups come from Unicode's
[`emoji-test.txt`](https://unicode.org/Public/emoji/16.0/emoji-test.txt), and their names and
keywords from the [Unicode CLDR](https://cldr.unicode.org) annotations
([cldr-json](https://github.com/unicode-org/cldr-json)). `scripts/make-emoji-data.swift`
turns them into the files in `Sources/EmojiPlugin/Resources` at build time.

```
UNICODE LICENSE V3

COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2024 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
```
