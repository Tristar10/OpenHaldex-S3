# Third-Party Notices

OpenHaldex-S3 is licensed under the MIT License. This file records upstream
project provenance and attribution for work that OpenHaldex-S3 builds on or
interoperates with.

## OpenHaldex / A Banging Donk

- Upstream project: OpenHaldex / OpenHaldexT4 by A Banging Donk
- Repository: <https://github.com/ABangingDonk/OpenHaldexT4>
- License basis: permissive / MIT-compatible reuse as publicly stated by the
  original author and carried forward by the OpenHaldex project lineage.

OpenHaldex-S3 acknowledges A Banging Donk as the originator of the OpenHaldex
platform. The wider OpenHaldex ecosystem, including later C6 and S3 work,
traces back to the original OpenHaldexT4 project and its Gen 1 Haldex control
work.

## OpenHaldex-C6 / Forbes Automotive

- Upstream project: OpenHaldex-C6 by Forbes Automotive
- Repository: <https://github.com/Forbes-Automotive/OpenHaldex-C6>
- License basis: MIT License.

OpenHaldex-S3 acknowledges Forbes Automotive for reverse-engineering and
implementing substantial Gen 2, Gen 4, and Gen 5 Haldex CAN frame behavior, and
for introducing the learned Haldex output calibration table concept.
OpenHaldex-S3 includes and interoperates with this Haldex generation support
and related implementation knowledge where applicable.

## OpenHaldex-S3 / SpringfieldVW

- Project: OpenHaldex-S3 by SpringfieldVW / Chris "meatro"
- Repository: <https://github.com/meatro/OpenHaldex-S3>
- License basis: MIT License.

OpenHaldex-S3 includes firmware, web UI, data assets, PlatformIO project
structure, release metadata, and documentation under the MIT License.

OpenHaldex-S3's project-specific work includes the ESP32-S3 / LilyGO T-2CAN
port, full HTML/CSS/JavaScript web UI, LittleFS web app structure, local
name-service support, HTTP API control, live map editing and interpolation,
PlatformIO project structure, Wi-Fi setup flow, CAN View UI, GVRET /
SavvyCAN-oriented tooling, onboard diagnostics, OTA/update structure, parked
sleep power saving, and related user-facing development workflow.

## Lineage Summary

The OpenHaldex project history is bidirectional after the initial C6 and S3
work:

`OpenHaldexT4 -> OpenHaldex-C6 -> OpenHaldex-S3 -> OpenHaldex-C6`

OpenHaldex-C6 is downstream from A Banging Donk's OpenHaldexT4 work for the
original platform lineage. OpenHaldex-S3 is downstream from early C6 work for
Gen 2/4/5 Haldex support. OpenHaldex-C6 later imported OpenHaldex-S3-derived
work back into C6 on 2026-02-08 in the `S3 port onto C6` commit. As a result,
modern C6 feature families such as the web UI, maps, CAN View, API control,
PlatformIO structure, Wi-Fi/web workflow, and release metadata include
OpenHaldex-S3-derived lineage, while C6 remains credited for Gen 2/4/5 CAN
reverse-engineering and learned calibration-table work.

## DJI R SDK / Osmo GPS Controller Demo

- Repository: <https://github.com/dji-sdk/Osmo-GPS-Controller-Demo>
- The iPhone app's camera remote (`ios/OpenHaldex/Track/Core/DJIRemote.swift`) is written
  from DJI's protocol document in that repository. The document is offered under DJI's
  End User License Agreement. Not affiliated with or endorsed by DJI.

## Osmosis / Konrad Iturbe

- Repository: <https://github.com/KonradIT/osmosis>
- License: MIT License.
- Source of the notes on how an Osmo Action 6 reports its status, and of the protocol for
  listing and downloading clips (`MEDIA_PROTOCOL.md`), which
  `ios/OpenHaldex/Track/Core/DJIMedia.swift` implements.
- Two clip lists from its tests are included in
  `ios/CoreTests/Tests/TrackCoreTests/MediaTests.swift`.

```text
MIT License

Copyright (c) 2026 Konrad Iturbe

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

## Barlow Condensed

- Upstream project: Barlow by Jeremy Tribby, <https://github.com/jpt/barlow>
- Used for: the text in the video overlay (`ios/OpenHaldex/Track/BarlowCondensed-BoldItalic.ttf`, Latin
  characters only, converted from the npm package `@fontsource/barlow-condensed`)
- License: SIL Open Font License 1.1

```text
Copyright 2017 The Barlow Project Authors (https://github.com/jpt/barlow)

This Font Software is licensed under the SIL Open Font License, Version 1.1.
This license is copied below, and is also available with a FAQ at:
http://scripts.sil.org/OFL


-----------------------------------------------------------
SIL OPEN FONT LICENSE Version 1.1 - 26 February 2007
-----------------------------------------------------------

PREAMBLE
The goals of the Open Font License (OFL) are to stimulate worldwide
development of collaborative font projects, to support the font creation
efforts of academic and linguistic communities, and to provide a free and
open framework in which fonts may be shared and improved in partnership
with others.

The OFL allows the licensed fonts to be used, studied, modified and
redistributed freely as long as they are not sold by themselves. The
fonts, including any derivative works, can be bundled, embedded, 
redistributed and/or sold with any software provided that any reserved
names are not used by derivative works. The fonts and derivatives,
however, cannot be released under any other type of license. The
requirement for fonts to remain under this license does not apply
to any document created using the fonts or their derivatives.

DEFINITIONS
"Font Software" refers to the set of files released by the Copyright
Holder(s) under this license and clearly marked as such. This may
include source files, build scripts and documentation.

"Reserved Font Name" refers to any names specified as such after the
copyright statement(s).

"Original Version" refers to the collection of Font Software components as
distributed by the Copyright Holder(s).

"Modified Version" refers to any derivative made by adding to, deleting,
or substituting -- in part or in whole -- any of the components of the
Original Version, by changing formats or by porting the Font Software to a
new environment.

"Author" refers to any designer, engineer, programmer, technical
writer or other person who contributed to the Font Software.

PERMISSION & CONDITIONS
Permission is hereby granted, free of charge, to any person obtaining
a copy of the Font Software, to use, study, copy, merge, embed, modify,
redistribute, and sell modified and unmodified copies of the Font
Software, subject to the following conditions:

1) Neither the Font Software nor any of its individual components,
in Original or Modified Versions, may be sold by itself.

2) Original or Modified Versions of the Font Software may be bundled,
redistributed and/or sold with any software, provided that each copy
contains the above copyright notice and this license. These can be
included either as stand-alone text files, human-readable headers or
in the appropriate machine-readable metadata fields within text or
binary files as long as those fields can be easily viewed by the user.

3) No Modified Version of the Font Software may use the Reserved Font
Name(s) unless explicit written permission is granted by the corresponding
Copyright Holder. This restriction only applies to the primary font name as
presented to the users.

4) The name(s) of the Copyright Holder(s) or the Author(s) of the Font
Software shall not be used to promote, endorse or advertise any
Modified Version, except to acknowledge the contribution(s) of the
Copyright Holder(s) and the Author(s) or with their explicit written
permission.

5) The Font Software, modified or unmodified, in part or in whole,
must be distributed entirely under this license, and must not be
distributed under any other license. The requirement for fonts to
remain under this license does not apply to any document created
using the Font Software.

TERMINATION
This license becomes null and void if any of the above conditions are
not met.

DISCLAIMER
THE FONT SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND,
EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO ANY WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT
OF COPYRIGHT, PATENT, TRADEMARK, OR OTHER RIGHT. IN NO EVENT SHALL THE
COPYRIGHT HOLDER BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY,
INCLUDING ANY GENERAL, SPECIAL, INDIRECT, INCIDENTAL, OR CONSEQUENTIAL
DAMAGES, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF THE USE OR INABILITY TO USE THE FONT SOFTWARE OR FROM
OTHER DEALINGS IN THE FONT SOFTWARE.
```
