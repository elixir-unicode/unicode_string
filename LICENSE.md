# License

Copyright 2018-2026 Kip Cole

Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file except in
compliance with the License. You may obtain a copy of the License at

    http://www.apache.org/licenses/LICENSE-2.0

Unless required by applicable law or agreed to in writing, software distributed under the License
is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or
implied. See the License for the specific language governing permissions and limitations under the
License.

---

# Unicode Data

Unicode String redistributes data files published by Unicode, Inc.:

* `priv/segments/*.xml` — the segmentation rules, tailorings and abbreviation suppressions of the Unicode Common Locale Data Repository (CLDR).

* `priv/pri555/` — the grapheme, word, sentence and line break state machine tables published with [PRI #555](https://www.unicode.org/review/pri555/), from which the break engines are generated.

The conformance test data under `test/support/test_data/` is taken from the Unicode Character Database (`*_break_test.txt`) and from ICU (`icu_rbbitst.txt`) under the same license; it is not part of the Hex package. The word and line break dictionaries downloaded by `mix unicode.string.download.dictionaries` come from ICU and are not part of the Hex package either. ICU's [LICENSE](https://github.com/unicode-org/icu/blob/release-79.1/LICENSE) gives their terms, including the separate terms of the Chinese and Japanese, Lao and Burmese word lists.

## Notice

The Unicode data is used under the Unicode License v3 (`SPDX-License-Identifier: Unicode-3.0`). The following notice is reproduced verbatim, as that license requires.

    COPYRIGHT AND PERMISSION NOTICE

    Copyright © 1991–2026 Unicode, Inc. All rights reserved.
    Distributed under the Terms of Use in https://www.unicode.org/copyright.html.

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
