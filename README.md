# CoolScan

> **Documentation and demonstration only.** CoolScan is customized to one specific
> laptop (paths, folder lists, the HWiNFO install location, a self-signed
> certificate trusted on that machine alone). It is **not** a general-purpose tool,
> it is not meant to be downloaded and run, and no built binary is published here.
> This repository exists to show *how Claude Code can be used to build a custom,
> one-off scanning tool for a problematic machine*, using one real case.

## The case

A Windows 10 laptop that heats up badly under sustained load. A single full
Microsoft Defender scan pegs the disk and CPU for hours, and the owner did not want
to risk overheating the machine to find out whether it was clean.

The ask, in plain words: *scan everything, but do it in pieces, watch the
temperatures, and stop if it gets too hot (the owner's rules: CPU stops at 101 °C, everything else at 90 °C by default).*

## The method

Everything is built from things Windows already has. The program is only the glue.

1. **Piecemeal, but complete.** One "pass" reproduces what a Defender Full scan covers,
   in small steps: (a) a Defender quick scan (running processes, memory, startup items,
   registry), then (b) every file on every fixed drive: the files sitting directly in the
   drive root, and every folder, system folders and the Recycle Bin included. Folders are
   split one level down (C:\Users three levels) so a heat stop only discards a small piece.
   File steps use Defender's own scanner
   (`MpCmdRun.exe -Scan -ScanType 3 -File <path>`) with its normal actions, so a threat
   is quarantined or removed as in a Full scan, and your exclusions apply. Folder links are not
   scanned directly (Defender follows them, so that would scan the target twice); the
   target is covered by its own folder. Defender's console output is kept and shown in the end-of-run report.
2. **Watch the heat.** Read live temperatures from
   [HWiNFO](https://www.hwinfo.com/)'s shared-memory interface (CPU package, chipset,
   SSD, GPU, ...). No driver of our own, no WMI guesswork.
   The free HWiNFO build switches that feed off after 12 hours; CoolScan notices, closes HWiNFO,
   turns Shared Memory Support back on in its settings file and restarts it, with no clicks.
3. **Guard.** If any sensor stays at or above its own limit for two consecutive
   readings, cancel the scan and stop the chain. CPU sensors use 101 °C (the chip
   throttles itself at about 100 °C); drive, chipset and GPU use the Stop box
   (default 90 °C). Between folders the app also waits for the machine to cool
   10 °C below that box value before starting the next piece.
4. **Remember.** Finished parts of the current pass are un-ticked next time, so an
   interrupted pass resumes where it stopped. When every part is done the pass is
   complete and the next run starts a fresh full pass with everything ticked.
5. **Tell the human.** A Windows notification and sound when the chain ends for any
   reason. This lives inside the program itself, so it does not depend on any chat
   session still being open (an earlier, script-based version used a watcher tied to
   the Claude session and silently died when the session restarted).
6. **Stay awake.** The app asks Windows not to sleep while a chain runs.

First real run (before this app existed, as scripts): four folders, about 2.5 hours,
peak readings CPU 63 °C, SSD 74 °C, chipset 72 °C, GPU 55 °C. The guard never fired.

## What it looks like in code

- [`src/CoolScan.cs`](src/CoolScan.cs): one file, WinForms, C# 5. It compiles with the
  `csc.exe` that ships with Windows, so there is no SDK to install.
- [`src/app.manifest`](src/app.manifest): marks the exe as "requires administrator",
  so double-clicking it produces one UAC prompt and nothing else to do by hand.
- [`build.ps1`](build.ps1): the compile command.
- [`sign.ps1`](sign.ps1): creates a local self-signed code-signing certificate
  (non-exportable key) and trusts it **for the current user on that machine only**,
  then signs the exe. Free, and enough to remove the "unknown publisher" label locally.
  It is not a substitute for a real certificate anywhere else.

## Testing it

Test Bench (the `TestBench` folder in this repo) drives CoolScan through switches that leave the user's own pass alone:

- `/plan <file>` writes the full step plan without scanning.
- `/run` starts a windowless test run. The exit code is 0 clean, 2 detections, 3 heat stop, 4 stopped, 1 errors, 5 no temperature feed.
  - `/only <file>` limits the run to the steps that cover the listed paths.
  - `/state`, `/log` and `/report` send its files elsewhere.
  - `/limit <C>` sets the stop limit.
  - `/feed <name>` reads a simulated sensor feed instead of HWiNFO's.
- `/feedcheck` runs only the HWiNFO feed repair.

The bench checks:

- coverage, file by file, against the plan;
- that Defender's own event log confirms every finished step;
- that planted antivirus test files are found;
- the heat guard, with simulated temperatures: the 90 °C stop, the 101 °C CPU limit, the cool-down wait, feed loss and resume.

## Things worth noting if you borrow the idea

- Only the Defender CLI, HWiNFO's shared memory and standard Windows APIs are used;
  nothing is downloaded, and the program makes no network connections.
- Every step uses Defender's normal actions: a threat found is quarantined or removed per
  your Defender settings, exactly as in a Full scan. The app itself never deletes anything.
- Trusting your own certificate is a security-setting change. Scope it, keep the key
  non-exportable, and use it for one app.
- HWiNFO's free version limits the shared-memory interface to 12 hours per session.
- Same limits as a Full scan: removable drives, mapped network drives and email are
  covered only if Defender is set to (on the author's PC they are off). Files Windows
  keeps locked (pagefile.sys and similar) show as skipped.

## Built with Claude Code

The design, the code and this README were produced in a Claude Code session on the
laptop itself: Claude read the machine's real state (Defender status, installed
tools, existing folders), proposed the method, built it, signed it, scanned its own
output, and tested it. The owner made the decisions (the heat limits: 101 °C for the
CPU, 90 °C default for drive/chipset/GPU; what to trust).

## License

No license is granted for reuse; this is a personal record. Read it, learn from it.
