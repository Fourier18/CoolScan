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
temperatures, and stop if it gets too hot (the owner's rule: only stop above 90 °C).*

## The method

Everything is built from things Windows already has. The program is only the glue.

1. **Piecemeal.** Scan one top-level folder at a time with Defender's own command-line
   scanner (`MpCmdRun.exe -Scan -ScanType 3 -File <folder> -DisableRemediation`).
   `-DisableRemediation` makes the scan report-only: it never removes anything.
2. **Watch the heat.** Read live temperatures from
   [HWiNFO](https://www.hwinfo.com/)'s shared-memory interface (CPU package, chipset,
   SSD, GPU, ...). No driver of our own, no WMI guesswork.
3. **Guard.** If any sensor stays at or above its own limit for two consecutive
   readings, cancel the scan and stop the chain. CPU sensors use 101 °C (the chip
   throttles itself at about 100 °C); drive, chipset and GPU use the Stop box
   (default 90 °C). Between folders the app also waits for the machine to cool
   10 °C below that box value before starting the next piece.
4. **Remember.** Folders completed in the last 30 days are un-ticked next time, so a
   long job can be finished across several sessions.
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

## Things worth noting if you borrow the idea

- Only the Defender CLI, HWiNFO's shared memory and standard Windows APIs are used;
  nothing is downloaded, and the program makes no network connections.
- The app reports detections; it never deletes, quarantines or edits files.
- Trusting your own certificate is a security-setting change. Scope it, keep the key
  non-exportable, and use it for one app.
- HWiNFO's free version limits the shared-memory interface to 12 hours per session.
- Files sitting directly in a drive root are not covered by per-folder scans.

## Built with Claude Code

The design, the code and this README were produced in a Claude Code session on the
laptop itself: Claude read the machine's real state (Defender status, installed
tools, existing folders), proposed the method, built it, signed it, scanned its own
output, and tested it. The owner made the decisions (the 90 °C rule, report-only,
what to trust).

## License

No license is granted for reuse; this is a personal record. Read it, learn from it.
