# Test Bench

A local test runner with a browser UI. Each test case walks one **trajectory**: Setup → Act → Observe → Verdict. Every step records its own evidence (tables, values, log excerpts), the log streams live, and a temperature trace is drawn when a case watches sensors. Every run is kept, so earlier runs can be reopened and exported as a single HTML file.

The bench works with any app. What it tests comes from **packs** (`packs/<id>/pack.json` plus one script per case). The first pack is CoolScan.

## Running it

Start menu → **Test Bench**. The launcher asks for admin rights, because cases scan and change settings. It starts the bench server on `127.0.0.1` (a random port from 47800 to 47899, with a fresh access token each start) and opens the bench in your normal browser. **Close the bench** in the left rail stops the server; it also stops by itself after 45 idle minutes. Runs are kept in `%LOCALAPPDATA%\TestBench\runs`.

## The CoolScan pack

| Case | Question | Changes things |
|---|---|---|
| A1 Plan against the disk | Is every file on every fixed drive inside exactly one CoolScan step? | no |
| A2 Execution trail | Did Defender itself record a finished scan for every step CoolScan says it ran? | no |
| A3 Planted test files | Does a CoolScan run find the standard antivirus test file in ten awkward places? | plants and removes test files |
| A4 Head to head | Do CoolScan and Defender's own Full scan find the same plants? (heat-watched) | plants files, runs a Full scan |
| A5 Known differences | Are the ways CoolScan differs from a Full scan the expected ones? | no |
| B1 Feed self-repair | Does CoolScan turn HWiNFO's sensor feed back on by itself? | restarts HWiNFO |
| B2 Drive too hot | Does a non-CPU sensor at the stop limit cancel a scan within two readings? | runs and cancels a scan |
| B3 CPU at 100 and 101 | Is the CPU limit exactly 101 °C? | runs and cancels a scan |
| B4 Cool-down wait | Does CoolScan wait within 10 °C of the limit and carry on once cool? | runs two scan steps |
| B5 Feed lost mid-run | If HWiNFO dies mid-run, is the feed back before the next step? | closes HWiNFO |
| B6 Resume after a heat stop | Does the next run pick up where the heat stop left off? | runs and cancels scans |
| C1 Report verdicts | Does each report lead with the verdict that matches what happened? | runs scans, plants one file |

How the evidence is gathered:

- **CoolScan hooks.** These switches leave the user's own pass alone:
  - `CoolScan.exe /plan <file>` writes the full step plan without scanning.
  - `/run` starts a windowless test run. Add `/only <file>` to limit the steps, `/state`, `/log` and `/report` to send its files elsewhere, `/limit <C>` for the stop limit and `/feed <name>` for the sensor feed. The exit code is 0 clean, 2 detections, 3 heat stop, 4 stopped, 1 errors, 5 no feed.
  - `/feedcheck` runs only the HWiNFO feed repair.
- **Defender's own record is the witness.** Scan events 1000/1001/1002 are joined by Scan ID, and detections are events 1116/1117.
- **Heat cases (B2, B3, B4, B6, C1) never need real heat.** `lib/sim.ps1` publishes fake temperatures in HWiNFO's shared-memory layout under its own name (`Global\CoolScanTestBench_SM2`), and CoolScan is pointed at it with `/feed`. The real HWiNFO is not touched.
- **The planted file is the standard harmless antivirus test file.** It is stored XOR-encoded in `lib/bench.psm1`, so no script holds the raw string. It is written only inside zip files and removed afterwards. Windows Security will show notifications during A3, A4 and C1.

**Guardrail:** any case that scans or changes settings is refused while CoolScan is open. CoolScan's heat cancel (`MpCmdRun -Cancel`) stops *every* Defender scan, so a test must never overlap a real pass. Read-only cases (A1, A2, A5) can run at any time.

## Writing a pack

`packs/<id>/pack.json` holds the pack's groups, cases and trajectories. A `guard` lists the processes that block mutating cases. `packs/<id>/helpers.ps1` is optional and is dot-sourced before each case. Each case script, `packs/<id>/cases/<caseId>.ps1`, uses the engine in `lib/bench.psm1`:

```powershell
Start-Step plan
Add-Evidence plan 'Plan' kv ([ordered]@{ Steps = 1061 })
Complete-Step plan passed '1061 steps.'
Set-Verdict passed 'Every file is covered once.'
```

The other helpers are `Add-Evidence` (kinds `kv`, `table` with `New-Table`, `lines`, `text`), `Wait-Bench` (a sleep that honours Cancel), `Add-Series` and `Add-SeriesPoint` (the temperature trace), `Start-Sim` and `Set-Sim` (the sensor simulator), `Read-Feed`, `Get-DefenderEvents` and `New-TestZip`. Cancel is cooperative: put cleanup in `finally` blocks.

## Building

- `make-icon.ps1` draws `src\TestBench.ico`.
- `build.ps1` compiles the launcher with the in-box C# compiler and signs it with CoolScan's local certificate.
- `install.cmd` installs everything (run it from Explorer, or let it run through `explorer.exe`, so it writes to the real AppData).
