# Changelog

## 0.7.1 (Dec 2026): a lab VM named `<hostname>.<site slug>`

- **CERT accepts a lab VM whose Proxmox name is its ledger `display_name`**
  ([midcoast-labs#42](https://github.com/MidCoast-Labs/midcoast-labs/issues/42)).
  From lab release LAB-261204-03, a new VM is named `<hostname>.<site slug>`
  on Proxmox (e.g. `DC-261204-00.example-lab`), so labs sharing a cluster
  can be told apart, and the ledger records that name as `display_name`.
  Before every power, snapshot or revert action CERT checks that the VM with
  that VMID carries the ledger's name; it now accepts the hostname or the
  `display_name`, and still refuses anything else (another suffix, or a dotted
  name the ledger doesn't record). An older CERT refuses the lab's new VMs, so
  update CERT before, or together with, that lab release. VMs built before it
  keep their hostname as their name and pass as before.

## 0.7.0 (Nov 2026): no clock in a run

- **The clock is gone**
  ([cert#6](https://github.com/MidCoast-Labs/cert/issues/6)). A scenario is
  about whether the repair works, not how fast it was, so CERT no longer
  times anyone, in any module. The clock belonged to the framework, not to
  modules, so no module can bring it back.
  - The run menu has no **Start the clock**. The other items keep their
    numbers (1, 3 to 9), as the fixture menu already skips some.
  - `Start-CertClock` is removed, and with it the `InProgress` state and the
    `handed over` event. A run goes Broken -> (Repaired) -> Reverted.
  - The header no longer shows `Clock: ... since handover`.
  - The `repaired` event says `check passed`, without `after <duration>`.
  - The report has no *Time to cause* or *Time to repair* rows; it keeps
    *Repair checks*. `Get-CertRunSummary` returns `CheckAttempts` and
    `Repaired` only.
  - *Past runs* shows `repaired yes/no` instead of the time to repair.
- **Timestamps stay.** Every event, *Record: cause identified* and notes
  included, is still in the timeline with its time, so the report shows when
  things happened and in what order.
- **Old run records** need nothing: one left `InProgress` with a
  `handed over` event still loads, can be checked and reverted, and shows
  that event in its timeline. A report written again from *Past runs* loses
  its two time rows.

## 0.6.0 (Nov 2026): password-pool without a snapshot; one prompt standard

- **A fixture can run without a snapshot**
  ([cert#4](https://github.com/MidCoast-Labs/cert/issues/4)). A new optional
  manifest field, `cleanup: cleanup.ps1`, says a module can be cleaned up
  instead of rolled back. It's allowed only with `kind: fixture` and
  `destructive: false`, and the file must be there. For such a module,
  **Start a scenario** asks *Take a snapshot first?*:
  - `y`: *Snapshot the lab and build the fixture?*, then everything as
    before, ended by the revert.
  - `n`: *Build the fixture without a snapshot?*, then
    `Start-CertRun -NoSnapshot`. Pre-flight skips the storage, RAM and
    `max_sets` checks; lab validation, the run id and the lock are as
    before. The run record has `revert: cleanup` and no `snapshot`, and the
    timeline says `no snapshot`.
  - Fixture menu item 9 becomes **Clean up and end the run**, with one
    question (*Delete the fixture's objects and the tool account, and end
    the run?*). It rolls nothing back: it runs the module's `cleanup.ps1`,
    deletes the engagement account by its SID, undoes the assessor's access,
    cleans up MGMT and its Proxmox Notes, has every DC pull replication,
    then sets the run to `Reverted` (`cleaned up` in the timeline) and
    removes the lock. If the module's cleanup, the account or the access
    fails, the run stays open with the error in the timeline (the other two
    are still tried); every step is safe to run again.
  - `Start-CertRun -NoSnapshot` refuses a module without `cleanup` before
    doing anything. Scenarios always take a snapshot.
- **The assessor's access is recorded.** Opening it now records, per
  machine, the firewall rules it added (a rule already there isn't counted),
  whether it made the WinRM HTTP listener, and `fDenyTSConnections` as it
  was (`assessor_access` in the run record). `Undo-CertAssessorAccess` puts
  them back; a revert still undoes them by itself.
- **password-pool 1.1.0** (needs CERT 0.6): has `cleanup: cleanup.ps1`, so
  the owner chooses a snapshot or not each time.
  - Everything it creates is flagged with `adminDescription` =
    `CERT password-pool <run id>`: users, pool groups, PSOs, and the pool OU
    when the build makes it (an OU that was there already isn't flagged).
    Reused pool users are re-flagged. The flag is set in both modes.
  - A pool user is now a flagged user in the pool OU. One without the flag
    is left alone, with a warning, and a planned name it holds gets a number,
    like a name taken outside the pool.
  - `cleanup.ps1` (new), on the PDC emulator: deletes only flagged objects,
    users in the pool OU, then pool-prefixed PSOs, then groups in the pool
    OU, then the OU if it's flagged and empty. It matches the flag, not the
    run id, so it also clears what an interrupted earlier run left; nothing
    is deleted recursively.
  - The options summary says how the run can end and names the flag;
    `solution.md` describes both endings and what a cleanup leaves behind
    (tombstones, logon and lockout events, used RIDs).
- **One prompt standard for the whole CERT menu.** Every yes/no question
  shows `[y/n/q]` and has no default: Enter or a typo asks again
  (`Answer y, n or q (q goes back).`). `q` goes back to the previous menu
  with nothing done, and without the "Enter to continue" pause. `Confirm-Cert`
  (`[y/N]`, where Enter, a typo and `q` all meant no) is gone; every prompt
  uses `Read-CertAnswer`, and `ConvertFrom-CertAnswer` (exported, tested)
  reads the answer.
  - Menu item 9: `q` at either question goes back to the run menu; the
    second question isn't asked.
  - *Update modules*: `q` stops asking about the sources still left.
  - A `bool` module option is a yes/no question (`[y/n/q]`, no default).
    Number and text options still show their default, and Enter takes it.
    `q` at any option goes back to the main menu.
  - The numbered lists (pick a module, snapshot sets, past runs, highest
    difficulty) take `q` as back, as well as Enter.
  - The rule is in `CONTRIBUTING.md` (Prompts) and `docs/module-spec.md`.
- Every module but `password-pool` is unchanged, and its `requires.cert` is
  still met.

## 0.5.2 (Nov 2026): module list easier to scan

- **List modules** and the picker in **Start a scenario**
  ([cert#2](https://github.com/MidCoast-Labs/cert/issues/2)) are now a
  table: a heading row (`MODULE  VERSION  CATEGORY  DIFF  SUMMARY`), one row
  per module, and a blank line between modules. Summaries now wrap inside
  their own column (a hanging indent), so wrapped text no longer runs under
  the module, version and category columns. DIFF is the bare number (or
  `?`). Lines stop one column short of the window's edge.
- When the window is too narrow for a summary column of 30 characters
  (below about 94 columns for List modules, about 98 for the picker), the
  summary and any problems go on their own lines under the module, indented
  6, as in 0.5.0, and the heading row has no `SUMMARY`.
- Colours: the heading row is Cyan, the module columns White, the summary
  Gray; problems stay Red. List modules starts with `Modules: n valid, m
  with problems`. The picker's numbers are unchanged.
- `Format-CertModuleList` takes `-Heading` and returns each line's `Kind`
  (`Heading`, `Row`, `Summary`, `Problem`, `Blank`); `IsProblem` stays.
- No module changes: every module's `requires.cert` is still met.

## 0.5.1 (Nov 2026): reads the lab's site folder

- **CERT reads the lab's site folder (LAB-261128-00); the old `inventory/`
  layout still works**
  ([cert#3](https://github.com/MidCoast-Labs/cert/issues/3)). The lab's
  release LAB-261128-00 moved a site's `site.yaml` and ledger
  `instances.yaml` into `site\`. CERT looked only in `inventory\`, so on a
  lab that had moved them it stopped at start-up with `Lab file not found:
  ...\inventory\site.yaml. Set lab_repo in cert.config.yaml ...`, which
  changing `lab_repo` couldn't fix. CERT now asks the lab's own
  `Get-LabSiteFile` (Lab.Inventory) where the site's files are, so it reads
  the same files as the pipeline: `site\`, else `inventory\` (the lab
  warns once that it's the old layout), and `MIDCOAST_LAB_SITE` on a
  workstation. The lab's errors (two `site.yaml` files; `MIDCOAST_LAB_SITE`
  set on MGMT) are shown as they are. A lab older than LAB-261128-00 is read
  from `inventory\` as before.
- A missing `site.yaml` or `instances.yaml` now says `Site file not found:`
  with the path and points to the lab CHANGELOG (LAB-261128-00) instead of
  `lab_repo`. A wrong `lab_repo` (no `inventory\lab.yaml` or Lab.Inventory
  module) still says to set `lab_repo`.
- No new setting: `lab_repo` is still the only one, and CERT still never
  writes to the lab repo. Only the comment in `cert.config.example.yaml`
  changes.
- **Update CERT together with the lab.** CERT 0.5.0 and earlier stop at
  start-up once a lab's site files are in `site\`.
- No module changes: every module's `requires.cert` is still met.

## 0.5.0 (Nov 2026): a readable module list

- **List modules** and the picker in **Start a scenario**
  ([cert#2](https://github.com/MidCoast-Labs/cert/issues/2)) showed each
  module on one line of about 150 characters, which wrapped in the middle of
  the summary in a normal window. Each module is now a header line (number,
  id, version, category, difficulty; columns as wide as the longest value)
  with the summary, and any problems, word-wrapped on their own indented
  lines to fit the window (120 columns when there's no window to measure).
  Modules from this repo no longer show the `cert/` prefix; a module from
  another source shows `(from <source>)` after its id. The numbers in the
  picker are unchanged. `Format-CertModuleList` builds the list.
- No module changes: every module's `requires.cert` is still met.

## 0.3.1 (Nov 2026): password-pool can finish its build

- **password-pool 1.0.1**
  ([cert#1](https://github.com/MidCoast-Labs/cert/issues/1)). The build
  stopped at the first bad-password bind with `The following exception
  occurred while retrieving member "Dispose": "The user name or password is
  incorrect."`, so it could never lock an account. Windows PowerShell's ADSI
  adapter binds again for any member called on a `DirectoryEntry`,
  `Dispose()` included, and with a wrong password that second bind threw
  from the `finally` block. Binds now use `LdapConnection`, which returns
  the result instead of throwing again. A planned logon that fails is a
  warning with the DC's reason (`data 52e`, `773`, `532`, ...), and an
  account that misbehaves while being locked out is a warning, not a failed
  build.
- Revert a run that failed this way before trying again: the pool objects
  it made are still there until the revert.

## 0.3.0 (Nov 2026): module options, fixtures, and password-pool

- **Modules can ask for options** (`options:` in `module.yaml`). The menu
  asks for each before the snapshot, with its default (Enter takes it),
  asks again for anything invalid, runs the module's `options_check` for
  rules across options, and shows its summary before "Snapshot the lab
  ...?". Scripts pass them as `Start-CertRun -Options @{...}`; invalid
  options stop the run before anything changes. `Get-CertModulePlan` shows
  what a module would do without touching the lab. Modules get them as
  `$Context.Options`; the run record and the report keep them.
- **Fixtures** (`kind: fixture`): modules that build something to look at,
  not repair. Their `verify.ps1` reads it back and should pass; a mismatch
  is a warning. The run menu has no clock, cause or repair, just a
  *Re-read*. The report shows the last read-back instead of times and
  repair checks. Fixtures never run blind and surprise runs skip them.
- **New fixture `password-pool` 1.0.0**
  ([cert#1](https://github.com/MidCoast-Labs/cert/issues/1)):
  a pool of AD users in known password and lockout states, for checking
  what a reporting tool says. Lockout and expiry come from pool PSOs applied
  through pool groups; the Default Domain Policy isn't touched. Every
  read-back writes `password-pool.csv`, the answer key, to the run folder.
- Existing modules are unchanged: scenarios with no options.

## 0.2.10 (Nov 2026): fixes for fsmo-holder-lost runs

- **The engagement account is on every DC before anything is broken.** CERT
  creates it on the first DC, which in a typical lab is the PDC emulator, the
  DC fsmo-holder-lost switches off a second or two later: before AD's own
  change notification (about 15 s) had told the other DC. CERT now pulls
  replication until every DC has the account (timeline: `account replicated`),
  and if one still doesn't after 2 minutes, the run is `BreakFailed` with
  nothing broken.
- **A `verify.ps1` that throws no longer counts as the break being visible.**
  "Check the break took" says the module's checks couldn't run, and why.
- **Both checks say what they're doing**: which machine's lab validation is
  running and how long it took, then the module's own checks. With a DC
  down, the lab's validation on the survivor took many minutes with nothing
  on screen.
- **The replication sync covers every naming context**, the DNS application
  partitions included (`Get-ADReplicationPartnerMetadata -Partition *` leaves
  them out), and reports what's still failing from each link's own count
  (`repadmin /showrepl /csv`), as the lab's REPL-001 does from
  LAB-261123-00. **Pre-flight runs it** before validating the lab.
- **The PDC lookup asks DCs Proxmox shows as running first**, so a scenario's
  switched-off DC no longer costs a minute in every check.

## 0.2.9 (Nov 2026): replication synced after a revert

- **Every revert (and the snapshot test) ends with each DC pulling every
  partition from each inbound partner** (`Sync-CertDcReplication`), and the
  timeline's new `replication` event says how it went. The DCs come back at
  slightly different moments, and a DC that tried to replicate from one still
  stopped kept a failure count (lab check REPL-001, error 1256). That blocked
  the next run's pre-flight until the next scheduled replication, up to an
  hour later.
- The SYSVOL repair uses the same pull. It pushed with `repadmin /syncall
  /AdeP`, which stops at the first partition it can't sync ("The naming
  context specified for this replication operation is invalid") and whose
  output CERT threw away.

## 0.2.8 (Nov 2026): the engagement account in MGMT's Notes

- **The engagement account and its password also go in MGMT's Proxmox
  Notes**, in a block marked with the run's name, and the revert takes the
  block out again (the rest of the Notes stays as it was). Whoever loses
  their session can find them with their Proxmox login. The timeline says
  where (`account in notes`, `notes cleared`), never the password. Anyone
  who can see MGMT in Proxmox can read them while the run is open.
- **admin-passwords-changed 1.0.3 no longer resets the account running
  CERT.** It reset every Tier 0 `-a` account, including the operator's own;
  after a dropped connection the operator couldn't sign back in to MGMT, and
  the run folder (readable only by that account) held the only copy of the
  engagement password. The briefing puts that account out of scope.

## 0.2.7 (Nov 2026): admin-passwords-changed can run

- **admin-passwords-changed 1.0.2.** Its break passed two lists as
  `-ArgumentList (, $admins), (, $skip)`, so each arrived on the DC as an
  array inside an array. The built-in Administrator was reset, then
  `Set-ADAccountPassword` refused the first Tier 0 account ("Cannot convert
  'name-a' to ... ADAccount") and the break stopped half-way. Its
  `verify.ps1` did the same with the changed accounts and the Domain Admins
  list, so the repair check couldn't pass.
- The module check flags `-ArgumentList` with several values where one is
  wrapped as `(, $x)`. docs/module-spec.md said to wrap array arguments that
  way; it now says only a lone array needs it.

## 0.2.6 (Nov 2026): modules can reach the lab again

- **Every module's `break.ps1` and `verify.ps1` now run in a scope of their
  own** (`Invoke-CertModuleScript`). CERT ran them from inside its own
  module, where PowerShell gives the script a new script scope that CERT's
  functions then used for their `$script:` variables. The WinRM session
  option came back empty, so `New-PSSession` refused before reaching the
  network: no break that connects to a guest could run, and every
  `verify.ps1` that does threw, which CERT counted as the break being
  visible. 0.2.5's new "Can't reach" reason is what showed it.
- 0.2.5's guess that a DC stopped answering after the setup step was wrong:
  it was this. The wait for the targets stays (it costs a second).

## 0.2.5 (Nov 2026): wait for the targets before breaking

- **Before the break, CERT waits (up to 5 minutes) until every target
  answers WinRM again.** On a test lab, one DC (the one running Tailscale)
  stopped answering for at least a minute right after the setup step, which
  changes each machine's firewall. The break couldn't connect, so dc-time-skew
  never broke anything. Why it stops answering isn't known yet; the
  timeline's new `targets ready` event says how long each target took.
- The break itself keeps trying to connect for 5 minutes, not 60 seconds.
- **"Can't reach" says why**: a port that didn't answer, a refused logon
  (with Windows' reason), or a machine with another VM's MAC, and how many
  attempts over how long.
- **A failed break is its own state, `BreakFailed`.** Before, the run looked
  normal: "Check the break took" ran and reported expected failures as
  "not seen yet", as if the break might still show. Now the menu says the
  break failed and to revert; the check, the handover and the clock refuse.
- `Invoke-CertTarget` takes `-TimeoutSeconds`. sysvol-replication-disabled's
  `verify.ps1` already passed it, so that call threw every time: its
  `sysvol-change-arrives` check could never pass.

## 0.2.4 (Nov 2026): SYSVOL after a revert

- **Every revert now ends with an authoritative SYSVOL sync from the PDC
  emulator** (`Repair-CertSysvol`, Microsoft KB 2218556). Rolling a DC back
  to a snapshot gives it a new VM-Generation ID. DFS Replication takes that
  as a restore and waits to copy SYSVOL from a partner. When every DC was
  rolled back, every DC waits for another, and SYSVOL stays stuck in initial
  sync (state 2, event 4614; lab check SYSVOL-002). All copies are the same
  snapshot, so declaring the PDC's copy the master loses nothing. It's
  skipped when SYSVOL is already Normal everywhere.
- The snapshot test does the same, and reports it.
- Menu 8 runs it on demand.

## 0.2.3 (Nov 2026)

- Pre-flight reads the VM storage's use again: storage over 2 GB overflowed
  an integer, so the check always said it couldn't read it.

## 0.2.2 (Nov 2026): consistent RAM snapshots without pausing

- The snapshot set is taken with every VM **unplugged** (network link down)
  instead of paused. QEMU can't continue a VM whose RAM was saved while it
  was paused ("Migration is not finalized yet"). Unplugged, the DCs still
  can't replicate between snapshots, so the set is still one moment of the
  lab. They're plugged back in when the last snapshot is done.
- A revert rolls every VM back (they come back unplugged, as snapshotted),
  then plugs them all in together.
- The storage-use warning now says why it couldn't read the storage.

## 0.2.1 (Nov 2026): fixes from the first real run

- After a RAM snapshot, a VM is resumed whatever QEMU calls its paused
  state (it may be `postmigrate`, not `paused`), and CERT checks it's
  running again. The first real run left the DCs frozen, and the next step
  couldn't reach them.
- After the snapshot, CERT waits up to 5 minutes for every VM to answer
  WinRM before it goes on. If setup fails, the message says the run is open,
  nothing was broken, and to revert.

## 0.2.0 (Nov 2026): the fixer works on MGMT

Written for MidCoast Lab compatibility 1.6 (LAB-261121-00 and later), which
has the snapshot rights and the CERT lock. A 1.5 lab works with the rights
added by hand (README).

- **No separate assessor needed.** The fixer signs in to MGMT with the
  engagement account and works from there (`assessor.role: MGMT`, the new
  default). A W11 or a fixed address still works; with no active W11, CERT
  falls back to MGMT and says so.
- **MGMT is never rolled back, so CERT cleans up there itself.** On revert it
  signs out the engagement account's sessions, removes any Remote Desktop
  grant it gave (a `standard` account gets MGMT's Remote Desktop Users for
  the run), and deletes the account's profile.
- The handover tells the fixer that MGMT's own settings, `C:\MidCoastLab` and
  the pipeline are out of scope.
- Run folders are readable only by the account running CERT (and SYSTEM):
  they hold the engagement password and, in a blind run, the scenario.
- **Lock file is JSON** (`scenario`, `started`, `snapshot`, `run`, `by`), as
  the lab's pipeline reads it. A blind run's lock doesn't name its scenario.
  Pre-flight warns when `lock_path` differs from lab.yaml's
  `handover.cert_lock_path`. A 0.1 plain-text lock is still read.
- A module target must be in the snapshot set: CERT refuses one that
  resolves to MGMT.
- Per-site Proxmox tags (lab 1.6) are used from the inventory.
  `cert-snapshots.sh` now matches `midcoast-lab` and every `midcoast-lab-<site>`
  by default.
- All six modules 1.0.1: briefings no longer say "work from the assessor".
  In `admin-passwords-changed`, MGMT's configuration (not MGMT) is out of scope.
- CI runs on `master`.

## 0.1.0 (Nov 2026): first release

Written for MidCoast Lab compatibility 1.5 (LAB-261105-04). Needs snapshot
rights on the lab's Proxmox role
([midcoast-labs#23](https://github.com/MidCoast-Labs/midcoast-labs/issues/23));
the README has the one-line fix until the lab ships it.

- Control panel (`Start-Cert.ps1`): update modules from this repo and extra
  git sources (shown first, fast-forward only); start a scenario or a
  surprise one; snapshot test; snapshot sets; past runs and reports.
- Runs, each with a record and a report:
  - pre-flight, including the lab's own validation
  - one consistent snapshot set of every lab VM except MGMT, with RAM
  - assessor access and the engagement account
  - break, then a check that it took
  - clock, milestones and notes
  - repair check: lab validation plus the module's checks
  - revert, with clocks set
- Six modules: `fsmo-holder-lost`, `dc-locator-records-deleted`,
  `dc-time-skew`, `sysvol-replication-disabled`, `admin-passwords-changed`,
  `gpo-deleted`.
- `tools/cert-snapshots.sh` for the Proxmox host owner; `tools/Test-CertModule.ps1`
  and offline tests, run in CI.

Not yet tested against a live lab: the first runs are the test.
