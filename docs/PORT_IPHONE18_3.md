# iPhone 17 (`iPhone18,3`) / iOS 27.0.1 (`24A446`) bring-up

> Target: iPhone 17 (`iPhone18,3`, arm64e), iOS 27.0.1 `24A446`
> (kernel `xnu-13432.2.10~2`, fileset base `0xfffffe0007004000`).
> Sideloaded from Windows with AltStore / Sideloadly / ESign (unsigned IPA).

This fork started as the iPhone 16e (`iPhone17,5`) / 27.0 RC (`24A435`) port.
The plan to reach the iPhone 17 is tracked milestone by milestone; this file
records what the first milestone changed and what to check on the device.

## What the profile gives us (and what is still 16e-only)

`Ping-2o/ios-offsets-db` already publishes a complete 68/68 `lara` profile for
`iPhone18,3` on `24A446` (`profiles/lara/iphone18,3-24a446.json`, Ed25519 signed
by the same key the app embeds), and the `lara-f2.pages.dev` Worker serves it.

Useful facts from that profile:

| Field | iPhone 16e / 24A435 | iPhone 17 / 24A446 |
|---|---|---|
| ANE kext | `AppleH16ANEInterface` | `AppleH16ANEInterface` (same) |
| F2 slot map | x20 365/366, x21 363/364, x28 293/294, adds 369/297 | identical |
| store / read chain | `+0x1f20` / `resource+0xa0 → out+0x80 → +0x1f28` | identical |
| HWX cpu subtype | 10 | 10 |
| kernel VA band | classic 39-bit, base `0xfffffff007004000` | **wide 42-bit, base `0xfffffe0007004000`** |
| top-byte tags | no | **yes (`preserve_tag`)** |
| sel0 LR kind | 4 candidates, window `0x10000000–0x70000000` | 4 candidates, window `0–0xffffc000` step `0x4000` |
| slide leak | decmpfs ResourceFork | decmpfs ResourceFork (live) + truncated-LZFSE `bvxn` (preferred) |

So the model crafting and the store/read chain look unchanged; the address
space (42-bit, tagged) and the per-build slide/targets are the parts of the
exploit still written for 24A435.

## Milestone 1: boot on the iPhone 17 and show the numbers

Changes in this milestone:

- **Bundled signed profile** — `lara/remote_profiles/iphone18,3-24a446.signed.json`
  ships in the app bundle. `lara_profile_init()` now selects, in order:
  verified cache (`Library/Caches/offsets_profiles/…signed.v4.json`) →
  bundled envelope → fail closed. `lara_profile_supported()` accepts either.
  Both paths run the same Ed25519 + canonical-JSON + completeness checks.
- **No kernelcache needed for the offsets** — `hasOffsets` is true when a
  signed profile is selected; the legacy XPF `kernelcache` path
  (`emergencyfixfunctiontobereplacedlateronquestionmark()`) only runs when no
  profile could be selected.
- **Diagnostics** — `lara_profile_diag_line()` / `lara_profile_diag_print()`
  print the device machine/build/kernel UUID, selected profile and source, VA
  layout and width, kernel base, slide-pin candidate count and ANE template
  presence. The app logs it at launch, shows it under
  Settings → Device Profile (with a copy button), and a CLI mode prints it:
  `-profilediag` (`exit 0` only when a profile was selected).
- **IPA in CI** — `scripts/build_ipa.sh` no longer requires `xcpretty` and
  keeps `build/xcodebuild.log`; the workflow uploads that log on every run.

Expected log lines on the iPhone 17:

```
(remote) startup cache valid machine=iPhone18,3 build=24A446
(offs) PROFILE SELECTED source=cached-signed machine=iPhone18,3 build=24A446 va_bits=42 slide_pin=4
(offs) initialized from signed profile (va_bits=42)
[profile] ready=1 device=iPhone18,3/24A446 uuid=… profile=iPhone18,3/24A446 source=cached-signed va=42-wide base=0xfffffe000700c000 slide_candidates=4 ane_template=1 offsets=68
```

If the Worker is unreachable or offline, `source=bundled-signed` instead; if the
kernel UUID on the device does not match `A5A62616-FA9C-337E-9C97-41BB2D427C63`
the profile is rejected and `ready=0` is printed.

## Building and sideloading from Windows

1. Push this fork to GitHub (`main`). The `build` workflow builds an unsigned
   IPA (`ldid -S`, entitlements from `Config/lara.entitlements`).
2. Download `lara.ipa` from the workflow run's artifacts (or the `nightly`
   release the workflow refreshes).
3. Install with AltStore / Sideloadly / ESign using your own Apple ID; the
   first launch needs network only for the profile refresh — the bundled
   envelope works offline.

## Device safety checklist

- The data-only rule still applies: no RO/SPTM/PCL writes, no kcall.
- Do not run the exploit yet on the new device until the wide-VA pointer path
  and the 24A446 slide targets are in (milestones 2–5); a mismatched pointer
  mask or slide ends in a kernel panic, not a silent failure.

## Device run: the ANE model-load budget (from the 24A446 log)

The first on-device run reached the proc walk: slide pinned `0x3008c000`,
calibration `C=0x39400`, wide-VA `allproc` reads returned tagged pointers and
pids were read from `proc+0x60`. It then stopped with `PROC_FAIL code=-3`
because the `kr` read-model load was refused (`replied=1 suc=0`).

Cause: aned allows about 125 `loadModel` calls per `_ANEDaemonConnection`.
Waiting does not drain that counter, and the old `krw_rotate_daemon_conn()`
called `alloc/init` on `_ANEDaemonConnection` instead of asking the class for a
fresh `daemonConnection`. Every `kread` is one model load (2 per proc), so a
walk over ~500 procs spends several connections' worth of budget.

Fix (ported from upstream v1.0.11):
- `krw_new_daemon_conn()` calls `+[ _ANEDaemonConnection daemonConnection]`
  (fallback `userDaemonConnection`) to get a real fresh connection.
- `krw_rotate_daemon_conn()` drops the old connection, sleeps, gets a new one,
  and (when no benign model is held) reopens the `ANEDriver` IOService user
  client.
- `krw_load_model_path()` rotates proactively every 72 successful loads
  (`KRW_MODEL_PACE_LOADS`), and on refusal it backs off and rotates, creating
  a new `_ANEModel` + sandbox extension per attempt.
- `krw_squeeze()` is bounded by `hw.memsize/3` (max 3 GiB) and a 4 s time cap,
  so the LZFSE leak groom cannot park gigabytes past jetsam headroom.

## Device run: reboot after the v1.0.11 port

With that build the phone rebooted (kernel panic) during the run. Two parts
of the upstream v1.0.11 change are unsafe on this wide-VA build:

- Closing and reopening the `ANEDriver` IOService client (`IOServiceClose(gConn)`)
  while `aned` still holds programs in its post-unload window can fault inside
  the ANE kext; the same symptom is reported upstream for other wide-VA phones.
- The bounded squeeze (memsize cap + 4 s time bound) takes a different
  allocation profile from the 24A435 groom.

This fork therefore:
- rotates only the `_ANEDaemonConnection` and *retires* the old object in
  `gRetiredConns` instead of releasing it, never touching `gConn`;
- restores the original squeeze loop (fill until `avail <= margin + chunk`,
  no memsize cap, no in-loop progress callback);
- writes every `[libkrw]` milestone line (and the self-test lines) straight to
  `Documents/lara.log` with `fsync`, plus the last milestone to
  `Documents/krw_stage.txt`, so the last line before a panic is on disk;
- `Logger.setuplogfile()` keeps the previous session's log across launches
  instead of deleting `lara.log` at app start.

## Device run: panic inside the slide-pin churn loop (fixed by upstream v1.0.12+)

The next run (restored squeeze, retired daemon connections, durable logging)
logged the full pin stage and then stopped between loop 3936 and loop 3968:

```
[libkrw] squeeze begin avail=3304MB cap=3312MB
[libkrw] pin: lzfse trigger ready squeeze=2944MB avail=385MB
[libkrw] pin loop=0 churn done made=512 ok=512 kr=0x0
...
[libkrw] leak loop=32 best=0xcd3d4000 cnt=2 mask=0x8 second=2 reads=256 nz=1393651
...
[libkrw] leak loop=3936 best=0x941b0000 cnt=3 mask=0x8 second=2 reads=31488 nz=8012400
```

So neither connection rotation nor the squeeze teardown was at fault: the
panic happened during the pin loop itself. Unlike the first run (pinned at
loop 556, hits=12, mask=0xf), this one never reached the 12-hit / 4-candidate
threshold in ~4000 loops and required ~2M `sel0` calls with 512 churn threads
per loop before the kernel panicked.

Upstream fixed this class of failure after v1.0.11:
- v1.0.12: park/harvest slide pin (park 800 threads on pipe reads, run sel0 on
  a budgeted subset, harvest freed kernel stacks on the stack_collect tick)
  instead of the endless churn loop, plus low-nibble MTE tag handling;
- v1.0.13: signed-profile scratch cell for selftest and socket carrier
  (removes the wide-VA PAC panic);
- v1.0.14–v1.0.20: wide-VA procbyname/RemoteCall fixes and compiler-clone
  transport for other ANE subtypes;
- v1.0.19/v1.0.22: slide-pin mask coverage, high-confidence timeout fallback
  and full low-VA check to reject false votes.

This fork now merges upstream `v1.0.23` (700a522), keeping:
- the bundled `iPhone18,3` / `24A446` signed profile and device diagnostics
  (`lara_profile_load_bundled_signed`, `lara_profile_diag_line`);
- durable `lara.log` / `krw_stage.txt` logging (`Logger.swift`, `libkrw.m`);
- the ad-hoc `codesign` fallback in `scripts/build_ipa.sh` and the
  `macos-15-intel` CI runner;
- retired `_ANEDaemonConnection` objects in `gRetiredConns`;
- upstream's bounded squeeze (the park/harvest pin needs it).
