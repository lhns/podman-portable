> Snapshot of 2026-12-08. The follow-ups are tracked as nodes in the [roadmap](../roadmap.md); this file is not updated.

# Cleanup review: podman-portable `pin-post070` and gvisor-windows `windows`

Date: 2026-12-08. Read-only. Nothing was edited, built or run locally.

Scope:
- **podman-portable:** `pin-post070` at 9e7f47c.
- **gvisor-windows:** `origin/windows` at 6a53c75433. The port code was reviewed with priority on changes since 4fc00e2f4 (v0.6.0): 193 files, +13.8k lines.

Tags:
- **[V]** I verified it in the code, the git history or the GitHub API.
- **[S]** A Sonnet bulk-read reported it and I did not re-check it. File and line come from that report.

Effort is S (under 1 h), M (half a day) or L (a day or more).

**Head:** the brief names gvisor-windows head a2a7864692. A fresh fetch shows `origin/windows` still at 6a53c75433. a2a7864692 is the local, unpushed upx merge (ADR 0051) on top of it.
- Findings are reviewed at 6a53c75433. I re-checked them at a2a7864692: all still apply.
- Line numbers that shift at a2a7864692:
  - `fsrewrite_windows.go` Decode calls: 458 and 501;
  - `aspace_windows.go` misindent: 735-736;
  - `process_windows.go` `ts = ts[:0]`: 893;
  - `patch_windows.go` zone const and `patchCode`: 226 and 234; ud2 blocks: 339 and 351.
- The new walk tests are in `ALL_TESTS`.
"Gate" names the CI leg that must pass after the fix.

---

## gvisor-windows

**Ranking across both parts:**
- Real bugs: G1, G8, G2, then G4 (unrun tests), G3, G5, G6, G9, G10, and G7 (low).
- Next, the cheap, safe drops: D2, D3, D5, `KEEP_AVX512`, the dead cgroup2fs code.
- Then the cleanups that need an owner decision: D4, D7, D8, the env-var drops.
- Then duplication: C1-C6.
- Then structure: S1-S6, after the upx merge (a2a7864692) is pushed and after the upstream merge.

### 1. Real bugs

**G1. upstream-merge cannot report a conflict: issues are disabled on the repo.** [V]
- Where: `.github/scripts/upstream-merge.sh:95-99` and `.github/workflows/upstream-merge.yml`.
- What: on a conflict the script runs `gh issue list/create`. Run 47750082125 (2026-12-07) conflicted in `pkg/sentry/fsimpl/gofer/gofer.go`, `runsc/boot/vfs.go` and `runsc/gofer/fs/lisafs.go`, with 207 upstream commits. It then logged `the 'lhns/gvisor-windows' repository has disabled issues`. Only a red scheduled run is left, and the conflict list is visible only in the log.
- Fix, either of:
  - write the report to `$GITHUB_STEP_SUMMARY` and drop the issue code and the `issues: write` permission;
  - enable issues.
- Risk: none, CI only. Effort: S.
- Also, outside cleanup: the upstream merge is now 207 commits behind, with 3 conflicting files.

**G8. `warnUnenforced` uses the Task as the context of a write on another goroutine.** [V]
- Where: `pkg/sentry/kernel/task_warn.go:44-52`. It calls `fd.Write(t, ...)` and `fd.DecRef(t)` inside `go func()`, with `t` as `context.Context`.
- What: a stderr that blocks (a full pipe) makes the write block through the task's blocker from a goroutine that is not the task goroutine. After the 100 ms timeout the task goes on running on its own goroutine while that one still uses `t`. This breaks the Task's single-goroutine contract, and the possible result is a race or a panic in `t.Block`.
- Fix: write with `t.Kernel().SupervisorContext()` (or a context carrying the task's credentials) inside the goroutine.
- Behaviour: only when stderr blocks. Gate: a unit test with a full pipe as stderr, plus the sentry-guests leg. Effort: S.

**G2. The debugger-side %fs runners decode the instruction length differently from the sweep.** [V; impact uncertain]
- Where:
  - `fsrewrite_windows.go:451-458`, in `fsFault`;
  - `fsrewrite_windows.go:494-500`, in `fsSplitRun`;
  - `scan.go:1690-1715`, in `splitFSAt`.
- What: each has its own `x86asm.Decode` plus `recover` closure.
  - `splitFSAt` falls back to `fsVexLen`, so it does mark a VEX/BMI %fs instruction as split. It sets int3 and records it in `as.fsSplit`.
  - `fsSplitRun` then decodes the joined bytes with `x86asm.Decode` only. That fails for the same instruction, `n == 0`, and the guest gets SIGILL (`reqFault, sig: 4`).
  - `fsFault` likewise returns false for such an instruction in rwx or unsure memory, which is then reported as a miss.
  - The sweep's `step` (`scan.go:1130`) also knows `cetLen` and `unknownLen`. `splitFSAt` does not, so it can disagree with the sweep about boundaries after an instruction that `x86asm` does not know.
- Fix: one helper, `insnLen(b []byte) int`, that does what `step` does (CET, Decode, `fsVexLen`, `unknownLen`). Use it in all three places. Add a unit test with a VEX %fs instruction split at a piece edge.
- Risk: a bug fix that changes behaviour only for %fs instructions `x86asm` cannot decode. Gate: rewrite and rewrite-fxsave legs, `TestFSUnsure*`, `TestFSInstructionSplitAcrossPieces` (see G4). Effort: S-M.

**G7. `cpu.stat` ends with `job_error ""`, a line whose value is not a number.** [V; downgraded to low]
- Where: `cgroup2fs/cpu.go:272`.
- What: `cpu.stat` is a flat-keyed file of unsigned integers. The line has been in the pinned ref since fc012f3a07, and pp `ci/workloads/oom/limits.ps1:29` runs `podman stats` against it. That check is part of the pinned CI, so Podman's own parser accepts the line.
- Risk that remains: other strict `key uint` parsers, such as cadvisor or monitoring agents, may reject the file. Unverified.
- Fix: drop the line, or print it only when there is an error. `nr_job_stuck` stays. Check that `limits.ps1:73`, which greps `job_`, still passes.
- Effort: S.

**G3. CI measures a knob that has no effect.** [V]
- Where: `windows-platform.yml:99-111`, the step "Oversubscription, with and without the spin limit".
- What: the step sets `WINSTUB_SPINLIMIT` to 4 and to 1000. `spinLimit` is read only under `policyLimit` (`context_windows.go:103`), and the default policy is `policyTokens` (`context_windows.go:84`). Both runs measure the same thing.
- Fix: delete the step, together with the spin policies in D3.
- Risk: none. Effort: S.

**G4. Four winstub tests never run in CI.** [V]
- What: `windows-platform.yml:26` keeps `ALL_TESTS` as a hand-written list of 85 names. These four are defined but not in it, and are not run anywhere else:
  - `TestAddressReuseAfterUnmap` and `TestFSInstructionSplitAcrossPieces` (`winstub_windows_test.go`);
  - `TestStartFailureMessage` (`startfail_windows_test.go`);
  - `TestStubFileReused` (`stubfile_windows_test.go`).
- Fix: add them. Better, have the step build the list from `winstub.test.exe -test.list .` minus an explicit exclusion list (`TestPolicyMatrix`, `TestCPUJobHelper`), so a new test cannot be forgotten.
- Risk: the tests may fail when first run. Treat that as a finding, not a regression. Effort: S.

**G5. `aspace_windows.go:704-706` is not gofmt-formatted, and CI has no gofmt check.** [V]
- What: the `if buf != nil { textBufs.Put(buf) }` block in `mapText` has a misindented body and closing brace.
- Fix: gofmt the file. Add `gofmt -l` over the port's directories to the `vet` job in `ci.yml` as a required step.
- Risk: none. Effort: S.

**G6. `preRepairOthers` keeps thread pointers alive, and its last line does nothing.** [V; minor]
- Where: `process_windows.go`, the end of `preRepairOthers`.
- What: `ts = ts[:0]` at the end assigns to a local that is never used again. `as.preBuf` still holds every thread from the last event until the next one, which delays GC of freed threads.
- Fix: `clear(ts); as.preBuf = ts[:0]`.
- Risk: none. Effort: S.

### 2. Dead code and knobs

**D1. Every WINSTUB_* / RUNSC_* / GVISOR_* variable.**
- Method: `os.Getenv`/`LookupEnv` grep on `origin/windows`, plus where workflows and scripts set each variable. podman-portable (pp) was grepped too.
- Verdicts:
  - **keep:** a real setting or a CI leg.
  - **keep (diag):** a diagnostic.
  - **drop:** remove the variable and the off path. Behaviour at the default is unchanged.
  - **test:** a test hook.
  - **upstream:** mention only.
- Default "on" means any value other than `0` keeps the feature. [V for all rows]

Sentry and platform settings:

| Var | Read at | Purpose, default | Set by | Verdict |
|---|---|---|---|---|
| `WINSTUB_FSMODE` | platform_windows.go:102 | native or rewrite; default from FSGSBASE (ADR 0020) | CI legs (`leg.ps1`), pp `ci/*.ps1` | keep |
| `WINSTUB_FPMODE` | platform_windows.go:134, cpuid/native_amd64.go:267 | xsave or fxsave; default from CPU | rewrite-fxsave leg, pp | keep |
| `WINSTUB_RESERVE_CREATE` | create_windows.go:46 | reserved creation (ADR 0035/0043), on | `-noreserve` legs | keep (escape hatch) |
| `WINSTUB_SANDBOX` | sandbox_windows.go:118 | off, low, lockdown, lockdown-noimp, appcontainer; default lockdown (ADR 0040) | sandbox matrix, `-appcontainer` legs | keep; drop the variants `low` and `lockdown-noimp` (D4) |
| `WINSTUB_SANDBOX_MITIGATIONS`, `_JOB` | sandbox_windows.go:123-128 | both on unless SANDBOX=off | sandbox matrix only | fold away with D4: lockdown is always m=1, j=1 |
| `WINSTUB_TRIPWIRE` | platform_windows.go:178 | instrumentation-callback tripwire, on (owner 11-30) | windows-profile, gvisor stress-run.ps1 | keep |
| `WINSTUB_FSPREREPAIR` | platform_windows.go:179 | pre-repair of other threads (results 3r), on in native mode | none | keep for one release, then drop |
| `WINSTUB_LAZYTEXT` | lazy_windows.go:41 | lazy patching (ADR 0047), on | none | keep; ADR 0051 rework is pending (S6) |
| `WINSTUB_FDERULE` | textdata_windows.go:52 | unsure ranges (ADR 0042), on | none | drop after v0.8 (accepted 12-02); uncertain |
| `WINSTUB_TEXTDATA` | platform_windows.go:348 | data-in-text hints (ADR 0029), on | gvisor `ci-run.ps1` mode `*-notextdata`, which no workflow uses | drop, with the script mode |
| `WINSTUB_EAGER` | platform_windows.go:343 | eager fork copy and exec map (ADR 0022), on | windows-stability (release-only, last run 11-28) | drop |
| `WINSTUB_TEXTCACHE` | textcache_windows.go:64 | text cache (ADR 0022/0034), on | windows-profile, windows-stability | drop, or keep (diag) |
| `WINSTUB_TEXTCACHE_MB` | textcache_windows.go:69 | cache bound, 128 | gvisor `pgstart-run.ps1` | keep (sizing) |
| `WINSTUB_TEXTRELOC` | textreloc_windows.go:50 | relocation of cache entries (ADR 0024), on | windows-profile | drop |
| `WINSTUB_RECYCLE` | recycle_windows.go:37 | stub recycling, on | windows-stability | drop |
| `WINSTUB_THREADREUSE` | process_windows.go:255 | thread reuse, on | windows-stability | drop |
| `WINSTUB_NOSHARE` | aspace_windows.go:61 | turns off sharing of read-only sections; **any** value, `0` included, turns it off | nothing (results 1h only) | drop |
| `WINSTUB_SPARES` | platform_windows.go:177 | winstub's own spare stubs, **0** ("no gain measured") | windows-stability | drop, with the code (C3) |
| `WINSTUB_POLICY` | context_windows.go:76 | spin policy: limit, always or tokens; default tokens | sentry-guests podman step and its hang hunt | drop, with the policies (D3) |
| `WINSTUB_SPINLIMIT` | platform_windows.go:166 | used only by policy limit | windows-platform oversubscription step (G3) | drop |
| `WINSTUB_TOKENS` | platform_windows.go:167 | spinning tokens, NumCPU/2 | nothing | make it a const, or keep (tuning) |
| `WINSTUB_STUBSPIN`, `WINSTUB_CTLSPIN` | process_windows.go:42-43 | spin budgets, 3000 and 20000 | the "Spin tuning" step of windows-platform, on every push | consts; move the step to windows-profile |
| `WINSTUB_REPLACE_STALLED` | process_windows.go:263 | old thread-replace workaround, off; its own comment says it can leave the loader lock held | gvisor `ci-run.ps1` mode `native-replace`, which no workflow uses | drop |
| `WINSTUB_DELTACHECK` | textdelta_windows.go:79 | checks every delta against a full comparison (`==1`) | nothing; tests set `deltaCheck` directly (winstub_windows_test.go:84) | drop the env read, keep the var |
| `WINSTUB_DEBUG` | winapi_windows.go:91 | debug log | several workflows | keep (diag) |
| `WINSTUB_TRACE` | trace_windows.go:27 | timed trace | several workflows | keep (diag) |
| `WINSTUB_FSUD2` | fsrewrite_windows.go:43 | every %fs goes to the debugger | windows-profile, sentry-guests | keep (diag) |
| `WINSTUB_FSLOG` | fsrewrite_windows.go:46 | logs threads moved out of veneers | nothing (results 1o) | fold into `WINSTUB_DEBUG` |
| `RUNSC_FILE_CACHE_MAX` | pgalloc_cache_windows.go:21 | page-cache bound (ADR 0038) | documented in pp README, pp `oom/limits.ps1` | keep |
| `RUNSC_IDLE_HEAP_RELEASE` | runsc/boot/idleheap_windows.go:37 | idle heap release, 5 s (ADR 0033) | gvisor `mem-run.ps1`, `pgstart-run.ps1` | keep |
| `GVISOR_ASPOOL` | runsc/boot/loader.go:1303 | spare address spaces, 2 | windows-profile | keep |
| `RUNSC_CPUPROFILE`, `RUNSC_HANG_DUMP`, `RUNSC_MEM_DUMP`, `GVISOR_PROFSTATS` | winrunsc/main_windows.go:47,53, memdump_windows.go:36, kernel/profstats.go:15 | profiling and hang hunts | workflows, pp CI | keep (diag) |
| `GVISOR_NO_FAULT_STACK` | safecopy_windows.go:48 | its comment says "S9 experiment, branch dispatch-depth only" | `windows-dispatch-depth.yml` only (last run 11-27 on branch dispatch-depth, cancelled) | drop, with that workflow |
| `GVISOR_TEST_LOG_STALL` | winrunsc/main_windows.go:432 | test hook in the production runsc (results 3e) | runsctest | test; acceptable, costs one Atoi at init |

Test-only hooks (keep):
- `WINSTUB_MATRIX`, `WINSTUB_ESCAPE_EXPECT`, `WINSTUB_RELOC_BINARIES`, `WINSTUB_SCAN_BINARIES`, `WINSTUB_CPUJOB_HELPER`;
- `GVISOR_ADMIN_PROBE`, `GVISOR_EROFS_DIR`, `GVISOR_PROBE_DIR`, `GVISOR_SIGLAT`.

Upstream (mention only):
- `RUNSC_PATH`, `RUNSC_START_TIME_NANOS`, `RUNSC_REEXEC_TIME_NANOS`;
- `GVISOR_SIDECAR_BINARIES_DIR`, `GVISOR_ENFORCE_RELEASE`, `GVISOR_SAVE_RESTORE_AUTO_EXEC_MODE`.

Set by scripts, read by nothing:
- **`WINSTUB_KEEP_AVX512`.** It is set in gvisor `tools/windows/podman/appmem-run.ps1:20` and in four pp scripts: `ci/acceptance.ps1:10`, `ci/isolation-probes/probes.ps1`, `ci/workloads/agent-workspace/aw.ps1` and `ci/workloads/run.ps1`. AVX-512 is no longer hidden (roadmap `platform-avx512-default-check`). Drop it everywhere. pp `acceptance.ps1:14` also logs it.
- **gvisor `tools/windows/podman/ci-run.ps1` modes `*-notextdata` and `native-replace` (lines 10 and 22).** No workflow passes them.

Names that appear only in `docs/results/*` or as history in ADRs are dated records, not stale docs: `GVISOR_WINHOST_SYNC`, `WINSTUB_WXPATCH`, `WINSTUB_WXWINDOW`, `WINSTUB_LAZYANON`, `WINSTUB_TEXTLIGHT_MB` (ADR 0034 says it goes). No change needed.

**Mixed truthiness.** [V] Three conventions are in use:
- `!= ""`: `NOSHARE`, `FSUD2`, `FSLOG`, `TRACE`, `DEBUG`;
- `!= "0"`: most of the others;
- `== "1"`: `DELTACHECK`.

So `WINSTUB_NOSHARE=0` turns sharing *off*. Invalid values are also handled unevenly:
- a bad `WINSTUB_POLICY` or `envInt` value is silently ignored;
- `WINSTUB_FSMODE`, `FPMODE` and `SANDBOX` fail start-up.

Fix: after the drops above, one helper (`envOn(name, def bool)`) and the error-on-invalid rule for the remaining knobs. Risk: changes what odd values mean. Effort: S.

**D2. A second pool of spare stubs, off by default.** [V]
- Where: `platform_windows.go:78-83` (fields), `:197-241` (`takeSpare`, `startSpares`), the `takeSpare` call in `NewAddressSpace`, and `Close`.
- What: `runsc/boot/loader.go:1303` already wraps winstub in `platform.NewASPool` with 2 spares by default (`GVISOR_ASPOOL`). winstub's own spares default to 0, and their comment says "no gain measured".
- Fix: delete the winstub spares, `WINSTUB_SPARES`, and the spares loop in `windows-stability.yml:58-68`.
- Risk: none at the default. Gate: the platform tests. Effort: S.

**D3. Three of the four spin policies are experiments.** [V]
- Where: `context_windows.go:67-85` and the `policyLimit`, `policyAlways` and `policyAdaptive` branches of `decideSpin`.
- What:
  - The default is `policyTokens`.
  - `policyAdaptive` cannot be selected through `WINSTUB_POLICY`; only `TestPolicyMatrix` sets it, by assignment. Yet the `decideSpin` doc comment describes the adaptive score as if it were the mechanism.
  - CI still runs gopodman under three policies per leg on every push, plus a 40-run "Hunt for hangs (limit policy)" (`windows-sentry-guests.yml:236-262`, continue-on-error).
  - The adaptive scores are still updated on every wait under every policy (`context_windows.go:277,284,316`), though only `policyAdaptive` reads them. That is dead work on the syscall path.
- Note: the gopodman policy loop ("Podman-shaped stress") is **not** continue-on-error, so it gates. Removing limit and always drops only the gate on code that goes away; keep the step with the default policy. The hang hunt is continue-on-error.
- Fix: keep only tokens. Remove `WINSTUB_POLICY`, `WINSTUB_SPINLIMIT`, `spinLimit`, the `ctlScore`/`stubScore`/`nwaits` fields and `scoreUpdate`, `TestPolicyMatrix`, and the two CI steps. Rewrite the `decideSpin` comment for tokens.
- Risk: none at the default. Gate: the platform and sentry-guests legs. Effort: S-M.

**D4. The sandbox variants `low` and `lockdown-noimp`, and `off` with mitigations or job.** [V]
- Where: `sandbox_windows.go:38-48` and `:240`, `buildLow`, the `sbLockdownNoImp` early return; `windows-platform.yml:140-141`.
- What: ADR 0040 accepted lockdown with mitigations and job. These variants exist only for the "Sandbox variants" matrix: 14 configurations × admin and user, about 7 min per push, continue-on-error. The tests that can fail CI (`TestStubEscape`, `TestStubToken`, `TestStubHandles`, `TestStubStart`) are also in `ALL_TESTS` under the default lockdown.
- Fix: keep off (escape hatch), lockdown and appcontainer (ADR 0050 opt-in). Drop low and lockdown-noimp, and `_MITIGATIONS`/`_JOB`. Shrink the matrix to off, off-expect-open, lockdown, and appcontainer m0/m1.
- Risk: no change at the default. **Needs an owner OK**, because the matrix is evidence ADR 0040 cites. Effort: S-M.

**D5. Production exports that only tests use.** [V]
- `scan.go:1230` `looksLikeData`: production calls `dataAround`. Move it to a test helper.
- `elfdata.Ranges` (`elfdata.go:146`) and `elfdata.FSUnsure` (`fsunsure.go:85`): production uses `Analyze`. Unexport them or move them to `export_test.go`, and update ADR 0029:12, which names `elfdata.Ranges` as the API.
- Risk: none. Effort: S.

**D6. A diagnostic that is always paid for.** [V]
- Where: `process_windows.go`, the `evMark` field and its `Store` on every %fs repair.
- What: it only splits a profstats class ("no other event since the thread's last return" against "after other events", results 3r).
- Fix: drop it, or store only under `profkeys.On`.
- Risk: none. Effort: S.

**D7. Dispatch-only workflows that have not run since 2026-11-27.** [V via the GitHub API]

| Workflow | Last run | Only it uses |
|---|---|---|
| `windows-dispatch-depth` | 11-27, branch dispatch-depth, cancelled | `GVISOR_NO_FAULT_STACK` |
| `windows-gcrepro` | 11-27, failure | |
| `windows-glibc-diag` | 11-27 | `tools/windows/disasm` |
| `windows-icb` | 11-27 | `tools/windows/icbprobe` |
| `podman-diag` | 11-27 | gvisor `diag-run.ps1`? (not checked) |
| `sentry-netpoll` | 11-27, failure | shares `tools/windows/syscalltests` with `syscall-tests` |
| `syscall-survey` | 11-26 | |
| `windows-debian-guest` | 11-27 | |

- Fix: delete each workflow with what only it uses, or list them as "experiment archive" in the ops track.
- Risk: none for releases. **Ask the owner**: some are cheap to keep as recipes. Effort: S.

**D8. gvisor-windows `release.yml` may be stale.** [V facts; uncertain conclusion]
- What:
  - It last ran on 2026-11-29 (v0.3.0, the last GitHub release here). Releases since then are podman-portable releases that pin a gvisor-windows commit.
  - `fs-flakes.yml` and `windows-stability.yml` are `workflow_call`ed only from it. Their last runs were 11-29 and 11-28.
- Question for the owner: is it still a gate? If not:
  - remove `release.yml`;
  - either fold fs-flakes and windows-stability into podman-portable's release gate or delete them;
  - drop the A/B knobs only they use (D1).

### 3. Duplication

**C1. Three hand-written instruction-length decoders.** [V] See G2: `splitFSAt`, `fsFault`, `fsSplitRun`, plus `step`. One helper fixes the bug and removes about 30 lines.

**C2. The audit exports repeat the per-site planning loop.** [V]
- Where: `ScanFS`, `FSWindows` and `FSUnpatchable` (`scan.go:1582-1785`).
- What: each repeats "for each %fs site: skip bad, `planFSWindow`, else `planFSPinned`", with always-true `free` callbacks. Only `tools/windows/fsscan` uses them.
- Fix: one internal iterator `fsPlans(code, minLen) []sitePlan`, and the three exports as thin views in `scan_audit.go`.
- Risk: none (fsscan workflow). Effort: S.

**C3. Two spare pools.** See D2.

**C4. The ud2 fallback is written out twice in `patchCode`.** [V]
- Where: `patch_windows.go`, the `unsure` branch and the final fallback. Both run the same four statements: set `0F 0B`, `ud2Sites`, `jot`, `st.ud2++`.
- Fix: `as.ud2At(code, base, off, &st)`. Effort: S.

**C5. The file-identity stat is written twice.** [V]
- Where: `mm/textdata.go:103-112` (`textDataOf`) and `mm/translated.go:41-48` (`translatorKeyOf`). Each has the same `need` mask and builds the same key.
- Fix: one `fileIdentity(ctx, fd) (textDataKey, sizeKnown, ok)`. Effort: S.

**C6. Two ELF builders test the same function, and they live in the wrong package.** [V]
- Where:
  - `winstub/fsunsure_windows_test.go`: `ehELF`, `TestFSUnsure`, `TestLazyELF`;
  - `winstub/unsure_test.go:359-684`: `buildEH`, `TestFSUnsureELF`, refusal counts.
- What: both test `elfdata.FSUnsure`, `Analyze` and `RefusalCount` from inside winstub. The `_windows` one runs only on Windows, though elfdata is portable.
- Fix: move both to `pkg/sentry/mm/elfdata`, keep `buildEH`, and express `ehELF`'s cases with it. They then run in `windows-sentry.yml:61`, which already tests elfdata.
- Risk: none. Effort: M.

**C7. The old sweep kept as a test reference.** [V; keep]
- `scanold_test.go`, 279 lines, keeps the pre-ADR-0027 sweep for `TestScanDifferential`.
- It still checks the parallel sweep's join, but it takes no `stops`, so the ADR 0046 path is not compared. That path is covered by `TestScanStops` and `TestScanStopsChunks` instead.
- No change. Note the limit in the file comment.

### 4. Stale comments and docs

All [V]:
- `sandbox_windows.go:36-38` says the variants are "experiments selected by WINSTUB_SANDBOX (default off)". The default is lockdown with mitigations and job (`parseSandbox`, ADR 0040).
- `stubasm/asm_amd64.s:232` says "the tripwire, WINSTUB_TRIPWIRE=1". It is on by default, and `=0` turns it off.
- `patch_windows.go:208-229`: the `patchCode` doc comment is split by the `zoneNoContext`/`zoneContext` const block. Its first half documents the const, and its second half is a detached `//` paragraph. Move the const above the comment.
- `context_windows.go`: the `decideSpin` comment describes the adaptive policy (D3).
- `safecopy_windows.go:47`: "branch dispatch-depth only", but the code is on `windows` (D1).
- **ADRs 0046, 0047, 0049 and 0050 still say "Proposed"**, and 0046/0047 also say "the number is provisional". All four are implemented on `windows`:
  - 0046: decoder stops, `unsureCtx.stops`;
  - 0047: lazy text, on by default;
  - 0049: `MapFileUnpatched`, the translator note;
  - 0050: AppContainer stubs, opt-in, which matches "Proposed (default off)".
  - The owner should set the status. I changed nothing.
- **ADR 0051 is not on `origin/windows`.** It arrives with the local, unpushed merge a2a7864692 (see the next section). **Push that merge before doing S1, S2 or any cleanup of `lazy_windows.go` or `mapText`.**
- Start-up cost numbers disagree:
  - `platform_windows.go` `NewAddressSpace` says "about 20 ms";
  - `loader.go:1300` says "about 10 ms";
  - ADR 0050 and results 3z measure 4 to 6 ms with the reserved creation.
  - Fix: one number with a reference. Effort: S.

### 5. Structure

**S1. `scan.go` (1785 lines, portable) holds five concerns.** [V] Split by moving code, with no logic change:
- `decode.go`: `step`, `classify`, `effects`, `cetLen`, `unknownLen`, `fsVexLen`, `modrmLen`, and the new `insnLen` (G2);
- `fsplan.go`: `parseFS`, `fsRaw`, `emit`, `planWindow*`, `buildFSVeneer`;
- `sweep.go`: `sink`, `sweepChunk`, `joinChunk`, `scanText`, `stopCursor`, `decodeRange`;
- `dataheur.go`: `badInsn`, `badBefore`, `dataAround`;
- `scan_audit.go`: the fsscan exports (C2).

Effort: M. Risk: none, if the moves are pure. Gate: `windows-fsscan` and the platform legs.

**S2. Move text patching out of `aspace_windows.go` (1390 lines).** [V]
- Move `mapText`, `patchText`, `reseam` and `fixHead` (about 450 lines) into `text_windows.go`, next to `textdata_windows.go`. `aspace_windows.go` keeps views, sections and the address-space lifecycle.
- Do it after `upx-copy-restore` merges (S6). Effort: M.

**S3. Move the elfdata tests into elfdata** (C6).

**S4. Run measurements on dispatch, not on every push.** [V]
- `windows-platform.yml` runs four continue-on-error measurement steps on every push: veneer cost, spin matrix, oversubscription (G3), spin tuning. The sandbox matrix is a fifth (D4). `windows-sentry-guests.yml` runs the hang hunt (D3). Its policy loop gates and stays, with the default policy only.
- These produce numbers, not gates. Move them behind a `measure` input, or into `windows-profile.yml`. That file is already 1022 lines of dispatch-only jobs; split it per job family if it grows further.
- Effort: S-M.

**S5. The hand-written `ALL_TESTS` list** (G4): derive it from `-test.list`.

**S6. Order of work.** Land `upx-copy-restore` (ADR 0051) and resolve the upstream-merge conflicts (G1) before S1 and S2. Both touch the same files, and a pure-move refactor first would make those merges harder.

### Not reviewed or partly reviewed (gvisor-windows)

Read in depth:
- the winstub patching path: `scan.go`, `patch_windows.go`, `fsrewrite_windows.go` (fault paths), `textdata_windows.go`, `lazy_windows.go`, the `mapFile`/`mapText`/`patchText`/`reseam` diff;
- `platform_windows.go`, `context_windows.go` (policy), the `process_windows.go` diff, `sandbox_windows.go` (about 470 of 616 lines);
- `mm/textdata.go`, `mm/translated.go`, `elfdata.go` (Analyze);
- the env vars, the workflows' triggers and their last runs.

Read only in part:
- the body of `patchFS`/`fsWindow`, `textdelta_windows.go` beyond the journal and check hooks, `textcache_windows.go`, `textreloc_windows.go`, `veneers_windows.go`, `recycle_windows.go`;
- most of the new tests beyond the checks named above.

The limits, unix-forward, gofer/winhost fsync, runsc, keys and tools/workflow-script areas are in the section **gvisor-windows, part 2** below.


### The unpushed upx merge a2a7864692 (light review)

The brief names head a2a7864692. That commit is the merge of `upx-copy-restore` (ADR 0051) into `windows`. It existed only in a local worktree (branch `upx-merge`) and was **not on `origin/windows`** (6a53c75433, its parent). The rest of this file reviews 6a53c75433.

The merge adds:
- `walk.go` (256 lines), `dr_windows.go` (185 lines) and lazy-text changes (+162 lines);
- changes to `textdata_windows.go`, `patch_windows.go` and `aspace_windows.go`.

I read `walk.go` and the `lazy_windows.go` diff. [V]
- **No new decoder.** The walker decodes with `step`, and `findCandidates` uses `badBefore`/`dataWindow`. G2's `insnLen` helper therefore covers it too.
- **`mapText` now takes 7 arguments**, and callers pass up to four `nil`s (`mapText(a, a+lazyPage, content, nil, nil, nil, reach)`). Fix: a small options struct (`textOpts{buf, data, unsure, reach}`). Effort: S.
- **`walker.walk` and `walker.search` repeat the same traversal** with different actions; `flowOf` drives both. This is acceptable; a shared visitor would save about 20 lines. Low priority.
- **`span{lo,hi int}` (walk.go) duplicates `rng{lo,hi uint64}`** at different integer widths. This is minor; keep it unless the code is touched again.
- **No new env vars.**
- **Not read:** `dr_windows.go` (the execute-breakpoint choice) and the walk tests.

### gvisor-windows, part 2: limits, unix forward, gofer/winhost, runsc, keys, tools

These areas come from the second Sonnet bulk-read. Items marked [V] I re-checked.

**Bugs**

- **G9. A CI mode no workflow uses sets a variable nothing reads.** [V]
  - `tools/windows/podman/ci-run.ps1:27`, mode `goavx512off`, sets `ENGINE_GODEBUG`, which nothing reads.
  - Delete it, together with the other unused modes of that script (D1). Effort: S.
- **G10. `appmem-run.ps1` builds its own leg environment.** [S; likely]
  - Its `switch` (line 20) does not dot-source `lib.ps1`/`Set-Leg`. When switching modes it never clears `WINSTUB_FPMODE`, `WINSTUB_SANDBOX` or `WINSTUB_RESERVE_CREATE`. It also has no `-noreserve`/`-appcontainer` legs, and it sets the dead `WINSTUB_KEEP_AVX512`.
  - Fix: call `Set-Leg`. Effort: S.

**gofmt**

- Not formatted [S, by reading; could not run gofmt]:
  - the import block of `pkg/sentry/pgalloc/pgalloc.go`, about line 36 (unsorted);
  - a double blank line after the license header in `cgroup2fs/memory_oom.go`, `io.go`, `cpu_throttle.go` and `limits_test.go`.
- G5 covers the same: `gofmt -w` plus a gofmt check in CI.

**Dead code**

- `cgroup2fs/warn.go:26-29,39`: `cpuWeightEnforced()` always returns true, so the `--cpu-shares` warning branch can never run. Delete both. [V]
- `cpuThrottle.timer` (`cpu.go:81`) is assigned at `cpu_throttle.go:56,104` and never read or stopped. Drop the field and keep the `AfterFunc` calls. [V]
- `ioCtrl.parent` (`io.go:49,60-63`) and the `ioParent` plumbing in `controllers.go` are written and never read, per the subagent. I saw no `ioCtrl`-typed `.parent` read, but `cgroup.parent` reads share the name. [S, likely]
- `tools/windows/podman/ldtest.sh` is referenced by nothing (one-off diagnostic). [S]
- `winhost.DirFlushes` (`host_windows.go:1503`) is exported but used only by tests. It could move to `export_test.go`. [S; optional]

**Duplication**

All [S]:
- `cgroup2fs/memory.go`: `memoryMax`, `memoryHigh` and `memoryLow` have the same Generate and Write bodies. One parameterised type would save about 60 lines. `limits_test.go` covers them. Effort: S.
- `cgroup2fs/io.go`: `sortedKeys` and a hand-written key sort. Use `slices.Sorted(maps.Keys(m))` for both.
- `gofer/directfs_owner.go`: the owner xattr value is formatted twice. Add a helper.
- `tools/windows/podman/*.ps1`: the shared library is `lib.ps1` (with `Set-Leg` from `tools/windows/ci/leg.ps1`).
  - Still duplicated:
    - `Get-MemTree` (appmem) and `Tree` (mem-run);
    - `Add` (apps-run:33, speed-run:24, pgstart-run:39);
    - `Lf` (apps-run:25, pgstart-run:37);
    - `Engine($action)` (pgstart-run:36, stress-run:29);
    - `ci-run.ps1:50` re-implements `Engine-Url`.
  - Move them to `lib.ps1`. Gate: the podman workflows. Effort: M.

**Stale comments and docs**

All [S]:
- `memory_oom.go:56` (`TryCharge`) says "It takes no locks". It takes `fs.memMu` (a leaf lock) through `lookupMemory`/`Uncharge`. Reword it, because it is part of the `MemCgCharger` lock contract.
- `docs/results/3u-unix-forward-eof.md`:
  - It ends with "Loop: run 47199637035 (pending)".
  - Its Fix section lists only `WSA_FLAG_NO_HANDLE_INHERIT`. The code (`unixhost_windows.go:21`) also sets `WSA_FLAG_OVERLAPPED` (results 3za).
  - These are dated records; update only the "pending" line.
- ADR 0043's reserve range was amended by ADR 0050. ADR 0043 has no pointer to it, though the code follows 0050. Add "amended by 0050" if the convention allows.

**Checked, nothing found** [S]:
- the memory charge and OOM rollback;
- the `cpu_group` lock order;
- `cpujob_windows.go`;
- the pgalloc charge/uncharge balance;
- the idle heap loop;
- the gofer reserve;
- the winhost junctions and `SyncDir`;
- the AppContainer/create token handling;
- `SetMountAttrAt` rollback;
- keys;
- unix-forward conns.

Two minor uncertain edge cases:
- a throttle can last one period after a weight or cpuset write creates a CPU group, and then heals itself;
- a `FALLOC_FL_KEEP_SIZE` allocate counts toward the reserve, which only makes it stricter.

All workflow and composite-action inputs are read.

**Not covered:** `runsc/winrunsc/*` beyond the diff; the consistency of `*_state_autogen.go`.

---

## podman-portable

### 1. Real bugs

**P1. The README describes the API on TCP 8888, which ADR 0013 removed.** [V]
- Where: `README.md:134`. It says "the engine listens on TCP 8888 inside the sandbox ... (the unauthenticated TCP listener is reachable from any container ...)".
- What:
  - The code relays only `/run/podman/podman.sock` (`spec_windows.go:91-100`).
  - docs/isolation.md:30 says it is fixed, and ADR 0013 says the same.
  - The README sends users to a security problem that no longer exists.
- Fix: "Podman listens only on `/run/podman/podman.sock` (linked as `/var/run/docker.sock`); runsc relays the pipe and the host socket to it (ADR 0013)". Effort: S.

**P2. The Windows per-user lock is a mutex released from whichever thread the goroutine is on.** [V code; likely]
- Where: `proc_windows.go:102-121`; `engine.go:139-143` (`defer release()` after `startOrAttach`, which waits on HTTP and timers).
- What: a Windows mutex is owned by an OS thread. The goroutine can move to another thread between `WaitForSingleObject` and `ReleaseMutex`. The release then fails with ERROR_NOT_OWNER, and the error is ignored.
- Impact: the mutex stays owned until that thread or the process ends. `runClient` keeps the process alive for the whole `podman` call, so a concurrent `podman-portable start` or client call of the same user can wait up to 15 min. The other process gets `WAIT_ABANDONED` when this one exits, and accepts it.
- Fix: `runtime.LockOSThread()` in `userLock`, and `UnlockOSThread` in the release closure.
  - The alternative, the file lock Linux uses, changes the scope from per-SID to per-data-dir. That is a behaviour change, so don't.
- Gate: Windows acceptance, plus one test with two concurrent clients if feasible. Effort: S.

**P3. untar follows symlinks it has just created.** [V code; low risk]
- Where: `untar.go:73-80`.
- What: symlink targets are written as they are. `inside()` checks entry names only lexically. A later entry under a symlinked directory is therefore written through the link, outside the root.
- Mitigation: the input is the CI-built, sha256-checked payload.
- Fix: before writing an entry, check that no parent component of its path is a symlink (`os.Lstat` walk), or extract with an `os.Root` (Go 1.24+). Do **not** reject absolute link targets, as the subagent proposed: a rootfs legitimately has them (`/bin -> usr/bin`).
- Add a test (G-gap below). Effort: S-M.

**P4. Small error-handling gaps.** [S]
- `client.go:56`: the `os.DevNull` handle is never closed.
- `upgrade.go:174-175`: prints "(<nil>)" when `rc2 != 0` and `err2 == nil`.
- `payload.go:112-118`: `tmp` is left behind after a failed `WriteFile` or `RemoveAll`; the next run cleans it up.

Effort: S. No behaviour change beyond the messages.

**Dropped:** the subagent's "shareHints prints a Windows hint on Linux" (client.go:93) is not a bug. On Linux `execClient` execs the client and never returns (`client.go:91`), so the call is unreachable there. That makes it dead code on Linux, which the build-split in PS1 tidies.

### 2. Dead code and inputs

- `WINSTUB_KEEP_AVX512`: set in 4 scripts, read by nothing. See D1 above. [V]
- `.github/workflows/workloads.yml:17-18`: `DOCKER_VERSION` and `COMPOSE_VERSION` are set but unused. That workflow fetches clients with `ci/fetch-clients.sh`, and only `.github/actions/clients` and ci.yml read the two vars. [V]
- `payload.go:44-46`: `payloadInfo.Image`, `PodmanVersion` and `GvisorWindowsRef` are never read. `pack.sh`/`pack-linux.sh` write them; keeping them in the JSON is harmless. [V]
  - Fix: drop the struct fields; keep or drop the JSON keys.
- `workloads-agent-workspace.yml:17` and `:99-102`: `inputs.x || '<default>'` fallbacks in a dispatch-only workflow duplicate the input defaults, including the agent-workspace SHA. [S]
- Linux leftovers [S]:
  - `instance.pipe` is computed with `user.Current` on Linux (`main.go:157`) and never used;
  - `installBinDir(string)` ignores its argument;
  - `pathAdd` on Linux always returns `(false, nil)`.
  - Fold these into PS1.
- `engine.go:170-172` removes `bin`, which `removeInstalled` (`install.go:134`) already did. [S]

### 3. Duplication

All [S]; I spot-checked the first two. Ranked by drift risk.

**PD1. The build jobs are copied into four workflows.**
- What: the Windows jobs `runsc`, `image`, `pack` and `launcher`, and the Linux jobs `runsc-linux` and `launcher-linux`, appear in ci.yml, workloads.yml, workloads-agent-workspace.yml and isolation-probes.yml.
- Drift already exists:
  - only ci.yml honours `gvisor_ref` and `debug_seccomp`;
  - only ci.yml builds `ttydrive.exe`;
  - the sidecar loops differ.
- Fix: one reusable `build.yml` (`workflow_call`) that the dispatch workflows call. gvisor-windows `ci.yml` already uses this pattern.
- Effort: L. This is the biggest maintainability win.

**PD2. The cache key `podman-image-v3-${{ hashFiles('engine/**') }}` is written 12 times.** It goes away with PD1.

**PD3. ci.yml repeats the same step blocks.**
- The ref resolution `ref=${GVISOR_REF:-$(tr -d ... < GVISOR_WINDOWS_REF)}` appears 4×, plus 2 variants.
- "Download the exe and rename it" appears 5×.
- "Engine logs" plus upload appears 5×.
- The Linux "fresh user" setup (useradd, `/run/user`, the podman-remote curl, sysctl) appears 7×.
- Fix: composite actions. Effort: M.

**PD4. PowerShell and shell helpers are copied across `ci/`.**
- The WINSTUB mode switch, 4 copies: `acceptance.ps1:8-14`, `probes.ps1:127-129`, `aw.ps1:24-26` and `workloads/run.ps1:15-20`. Move it to `ci/common.ps1`, and drop the AVX512 line in the same change.
- The engine wait loop, 4×.
- `Get-CommitMb`, 2×, identical.
- `Get-Runsc`, 2×.
- "Base64 a script into a container", about 10×.
- The host TCP port check, 3×.
- `bad`/`ok`/`step`/`as`, 4×, in the `.sh` tests.
- Effort: M.

**PD5. `pack.sh` and `pack-linux.sh` share a payload.json writer.** Extract one. Effort: S.

**PD6. The Go launcher duplicates code across the Windows and Linux files.**
- `startEngine` (`engine_windows.go:30-129` and `engine_linux.go:130-246`) shares the driver check, payload, share files, spec write, logs and the wait-for-ping loop.
- `cmdStatus`.
- The spec base mounts, args, env and devices (`spec_linux.go`, `spec_windows.go`).
- `apiSocket` is a const on Windows only; Linux hardcodes the path 3×.
- The timeout 300 is written 3×.
- Fix: shared builders in `spec.go` and `engine.go`. Effort: M.

### 4. Values pinned in several places

All [S]; Podman and v0.4.0 spot-checked.

| Value | Where |
|---|---|
| Podman 6.2.0 | `engine/PODMAN_VERSION`, `clients/CLIENTS`, `ci.yml:25`, `workloads.yml:16`, `storecheck.go:38` (`/v6.2.0/`), README ×4 |
| Docker CLI 27.3.1, compose 2.29.7 | `ci.yml:26-27`, `workloads.yml:17-18` (dead, see above), `clients/CLIENTS` |
| previous release `v0.4.0` | `ci.yml:246,295,300`, `upgrade-test.ps1:10`, `upgrade-test.sh:28` |
| agent-workspace SHA | `aw.yml:8,17`; `docs/agent-workspace.md:7,34,46` say 7d66d0b [V], stale |
| `mirror.gcr.io/library/alpine:3.20` | about 16 scripts |

Fix: ci.yml reads the client versions from `clients/CLIENTS`, keep `OldVersion` once, and keep the agent-workspace SHA in one input only.

A7 is settled: the `v0.4.0` release does have the Linux assets the upgrade test downloads (`gh release view`). [V]

### 5. Stale docs

- README:134, P1. [V]
- `docs/agent-workspace.md:7,34,46` say agent-workspace is at 7d66d0b; the workflow pins ee8d8939d. [V]
- The comment in `ci/linux-vm.sh:2-3` says "No /dev/kvm: reports skipped and exits 0". The code falls back to TCG (line 11), and `ci.yml:574-575` repeats the old claim. [V]
- README:105: the Linux `start` options omit `--disk-reserve`, which `usage_linux.go:22` has. [S]
- The status lines of ADRs 0011, 0012, 0001 and 0002 don't point to the ADRs that supersede parts of them (0017, 0013, 0004, 0006). All 17 ADRs say Accepted; none is a stale Proposed. [S]
- `engine/storage.conf` names overlay in its header, but `build-image.sh:39` bakes `driver = "vfs"` into the image and an env var picks the driver. Add a comment. [S]

### 6. Structure

**PS1. Regroup the files of `cmd/podman-portable`.** [S; low priority, one change]
- Platform helpers are scattered:
  - `selfHint` and `hiddenCommand` are in `engine_linux.go` but `proc_windows.go`;
  - `proc_windows.go` mixes locking, process control and ACLs.
- `client_<os>.go` mixes the client exec with install code (`installBinDir`, `placeAlias`, `pathAdd`). Move the install parts to `install_<os>.go`.
- `engineClient` lives in `upgrade.go` but is used by `engine.go` and `storecheck.go`. Move it to `engine.go`.
- `engine_linux.go` (412 lines) mixes preflight, DNS, start, supervisor and relay. Split out `supervisor_linux.go`.
- `sharehint.go` is Windows-only and compiled everywhere.

Do PD6 first, then this. Effort: M.

**PS2. CI.** PD1 is the structural change that matters: one reusable build workflow. Everything else is local.

### Gaps (podman-portable)

- **Not read in depth** (duplicates found by grep only): `ci/isolation-probes/probes.ps1`, `ci/app-check.ps1`/`.sh`, `ci/workloads/**/run.ps1`, `ci/workloads/agent-workspace/aw.ps1`.
- **No tests** for `extractTar` (P3), `cmdInstall`/`placeShims` or the Linux `relay`/`serve`. [S]
- **The capabilities check** is copied in `spec_linux_test.go:29` and `spec_windows_test.go:36`. [S]
