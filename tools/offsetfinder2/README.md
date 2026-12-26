# OffsetFinder2

A sh script that finds [Terminus](https://github.com/Revealer-team/Terminus) offsets for you from an IPSW link :)

Please note that Terminus only works with iOS/iPadOS 27.0 to 27.2.1.

It sits in `tools/offsetfinder2/`, run it from there : it reads the templates from the repo `resources/` and picks up a `device_profiles/<device>-<build>.json` evidence JSON when there is one.

## Use
```
./run.sh [IPSW URL / kernelcache.raw / Txt file contanining IPSW URLs (one per line)]
```
You can run the script without any argument but it will ask you for the IPSW URL or the kernelcache path in the process. You won't be able to do anything without installing dependencies. See next section.

for example :
```
./run.sh https://updates.cdn-apple.com/2026FallFCS/8cd333d4-1025-4e89-99a2-1373d2b5bfcb/iPhone19,2_27.0.1_24A446_Restore.ipsw
```
It writes `offsets/iPhone19,2 27.0.1 24A446.h`, paste the entry in `kProfiles[]` in `sources/krw/target_profile.m`.

`--device` is only needed when the IPSW shares one kernelcache between several devices (it will tell you when that happens) or when you give a local kernelcache (with `--build` too).

## Dependencies
- Python 3 and [capstone](https://www.capstone-engine.org/) (`pip3 install capstone`)
- [ipsw](https://github.com/blacktop/ipsw) (`brew install blacktop/tap/ipsw`), only if you give an IPSW link
- the repo `resources/` and `device_profiles/` (read in place, nothing to copy)
- an Internet connection

## What it finds
Most of the profile comes from the kernelcache and the ANE kext inside it, you shouldn't need any flags :
- kernelcache : staticKernelBase, imageSize, textExecBase, traceRingBase/Counter, scratchBase, hostVMInfo64*, bulkRead*, template sizes/sha256, hwxCPUSubtype, zeroMapCount
- ANE kext (`ane_kext.py`) : readSink/writeSink planes and readPostObjectLinkOffset
- `device_profiles` evidence or flags : exactBindVectorOffset (`0x160`), capabilities (validated baseline for subtypes 3/7/11; other subtypes use the generated `read_sN`/`zero_sN` carriers and default to that plan's `0xfef` NoTargetZero baseline, marked hardware untested), scratch/trace ring overrides

If something is missing it will tell you, the flags are :
```
--soc H18G                        HWX cpusubtype
--read-sink 237,238               readSinkLowPlane, readSinkHighPlane
--write-sink 93,94                writeLowPlane, writeHighPlane (0,0 = unpinned)
--read-post-object-link-offset 0x2710
--exact-bind-vector-offset 0x160
--zero-template zero_template
--scratch ring-tail               auto | linkinfo | data-pad | ring-tail | 0xADDR
--trace-ring bss-pad              auto | bss-pad
--capabilities 0xbff              capability names or hex mask
--no-bulk                         omit bulkRead*/bulkReadAck* (candidate rows)
```

## Notes
- iPhone12,8 24B156 uses two bss padding words for the trace ring; it is in the auto list (`BSS_PAD_RING`), `--trace-ring bss-pad` forces it for anything else.
- Subtypes 4/5/6/9/10 (A14/A15/A16/A18/A19) have no runtime-validated carrier yet. The bundled read and zero carriers are the generated `read_sN_template.hwx`/`zero_sN_template.hwx` (see Carriers), write/exact are subtype-7 templates retargeted to the profile subtype, so the generator defaults capabilities to `0xfef` (NoTargetZero / direct exact write, same route as the validated `ipad16,1` row). Please note that this is only a static derivation. Carrier admission and the proof have to be confirmed on hardware. If the device does admit the carriers and the on-device proof passes, the emitted row is complete and Terminus will run it as is. Profile lookup is machine/build only and the H12-only paths key on `read_h12_template`/subtype 3, so there is no other per-device gate; the generically derived fields are the same ones used by the shipped rows. The only other things that can break it are per-device quirks like iPhone12,8's bss-pad trace ring (the proof output would show it). `--capabilities` overrides the mask.
- writeLowPlane/writeHighPlane are not planar map planes (krw.m writes them at 0x6600 and 0x6734 in write_max_template.hwx), so `ane_offset_finder.py --plane 91,92 write_max_template.hwx` saying no maps is normal.
- readSink planes come from the kext and the geometry changes between builds: the 24B156 kexts give 235/236 + 91/92 + postLink 0, the 24A446/24A94425 kexts give 237/238 + 93/94 + postLink 0x2710 (on the same soc, e.g. iPhone12,8 24A446). krw.m only accepts readSinkLowPlane 235 or 237 for the generic read path, and the H12 native path needs the template maps at the profile planes: `read_h12_template.hwx` has 235/236 baked in, so a subtype-3 row with 237/238 is rejected by `KRWHWXResolveNativeReadLayout` (the generator warns).
- if the direct loader gives error 59 / `bad program image`, the target needs the compiler-clone transport with that arch/token. The generator notes print the compiler arch and the clone MLIR token for the profile's subtype (h15 / h15g for subtype 6) and the same rule. This is not tied to a subtype: A13 and iphone15,2-24a437 are the cases seen so far, other targets may need it too.
- exactBindVectorOffset is a field offset inside the ANE procedure object (`populateBindIO` reads +0x160/+0x168), not derivable from the kernelcache; every shipped row uses `0x160`, the 24C65 candidate row uses 0. `--exact-bind-vector-offset` overrides it.
- the shipped Terminus `iphone12,8-24A446` row disagrees with the 24A446 iPhone12,8 kernelcache (and with Terminus' own `tools/target_profile.py` output): its hostVMInfo64DataBase/bulkRead*DataBase are +0x8000, and its readSink/writeSink/postLink (235/236, 91/92, 0) are the 24B156 kext values instead of 237/238, 93/94, 0x2710. Generated rows follow the kernelcache.
- Why the 2 ? The first [OffsetFinder](https://github.com/c22dev/OffsetFinder) I built back then was for the KFD exploit !

## Model offsets
```
./ane_offset_finder.py ../../resources/read_template.hwx --soc H16 --plane 237,238
```
prints every PlanarMap's file offset, type, plane, assign, add and symbol names. `--soc H18` accepts both 10 and 11.

## Carriers
`tools/` builds a zero carrier for a generation that doesn't have one yet :
```
clang++ -std=c++17 -x objective-c++ -framework Foundation -framework CoreFoundation \
    -F/System/Library/PrivateFrameworks -framework ANECompiler -framework ANEServices \
    tools/compile_seed.mm -o compile_seed
mkdir -p /tmp/seed && cp ../model_building/h18_zero_seed.mil /tmp/seed/model.mil
./compile_seed h17 /tmp/seed /tmp/out zero
python3 tools/patch_zero_seed.py /tmp/out/zero_h17/model.hwx /tmp/out/zero_h17.hwx
```
`compile_seed` drives Apple's ANECompiler for any arch (`h13` to `h19`, h11/h12 reject this seed) with the extended Mach-O format, which gives a `__RUNTIME` model. `patch_zero_seed` turns that seed into the one pair zero carrier shape (m01/m00 -> planes 105/106 on the m00 group, like `zero_template.hwx`; the t0/t1 redirect belongs to Terminus' two pair `zero_h18_template` only). None of that has run on hardware yet, treat the output as a candidate carrier and RUN TESTS it first.

The zero carriers for subtypes 4/5/6/9/10 are already in `resources/` as `zero_s4_template.hwx` ... `zero_s10_template.hwx` and `template_plan` picks them for those subtypes (`ZERO_TEMPLATES`).

Read carriers come from the same compiler, with `read_seed.mil` (the 28 map graph `read_template.hwx` came from : promoted run z15..z09, common pair m01/m00) :
```
mkdir -p /tmp/seed && cp tools/read_seed.mil /tmp/seed/model.mil
./compile_seed h17 /tmp/seed /tmp/out read
python3 tools/patch_read_seed.py /tmp/out/read_h17/model.hwx /tmp/out/read_s9_template.hwx
```
`patch_read_seed` renames z08..z00 to b08..b00 and turns m01/m00 into the common pair (planes 237/238, types 0x80002/0x80001), which is what `KRWHWXResolveGenericReadLayout` expects. h13 switches to the padded 28 map layout at that size, so subtype 4 uses `read_seed_h13.mil` instead (27 maps : run z05..z00, 17 `a*` groups below m00, same vector index 17 and capacity 32).

The read carriers for subtypes 4/5/6/9/10 are in `resources/` as `read_s4_template.hwx` ... `read_s10_template.hwx` (`READ_TEMPLATES`). Write/exact carriers for those generations are still the subtype-7 templates retargeted.

## Distribution and license
This project uses GPLv3, as Terminus does. If you plan to use the offsets for distribution purposes, a credit is always verry appreciated :) Simply putting my name (c22dev) in your project credits allows me to continue the project as I can see it's being helpful ! Thanks if you do so !

## Credits
- [Revealer-team](https://github.com/Revealer-team/Terminus) - Terminus and its target profiles
- [0xjohnny](https://x.com/0xjohnny) - the ANE kernel exploit
- [coreml_to_ane_hwx](https://github.com/freedomtan/coreml_to_ane_hwx) - mil_to_hwx (BSD-3-Clause), compile_seed is based on it
