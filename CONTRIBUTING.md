# Contributing

New scenario modules are the most useful contribution. Read
[docs/module-spec.md](docs/module-spec.md) first.

1. Fork, then add `modules/<id>/`.
2. Check it: `./tools/Test-CertModule.ps1 -Path modules/<id> -LabRoot <midcoast-labs clone>`.
3. Run it against a lab of your own, at least twice from the same snapshot.
   Revert in between. Both times, check that the break shows up, that the
   reference fix passes *Check the repair*, and that the revert leaves the
   lab passing validation.
4. Open a pull request saying which lab release you tested on. CI runs the
   module check, the offline tests and shellcheck.

A change to an existing module raises its `version`. Changes to CERT itself
(`src/`, `Start-Cert.ps1`) need `tests/Run-Tests.ps1` passing, and a new test
for new behaviour.

Every module is reviewed as code that runs as a domain administrator: no
network calls outside the lab, no deleting VMs or disks, no secrets.

## Prompts

One standard for every prompt in the CERT menu (`Start-Cert.ps1`), for new
prompts too:

- **A yes/no question** uses `Read-CertAnswer`. It shows `[y/n/q]` and has no
  default: Enter, or anything but `y`, `yes`, `n`, `no` and `q`, asks again
  (`ConvertFrom-CertAnswer` decides, and is tested). It returns `'yes'`,
  `'no'` or `'back'`. Compare the answer with `'yes'` explicitly: `'no'` and
  `'back'` are both true as strings.
- **`q` means "back to the previous menu"**, with nothing done. Where `n` is
  a real answer (keep the snapshot set, take no snapshot), `q` is not the
  same as `n`. A caller that goes back returns `'reload'`, so the menu comes
  straight back without the "Enter to continue" pause.
- **A number or text prompt** shows its default in `[...]`: Enter takes it,
  or the owner types a value. `q` goes back here too, so a text option can't
  take the value `q`. A yes/no module option (`type: bool`) is a yes/no
  question: no default.
- **A numbered list** (pick a module, a snapshot set, a run) takes `q` as
  back, as well as Enter.
- Free text (a note, the fixer's name, the cause) and the "Enter to
  continue" pause ask for no choice, so they're not yes/no prompts.
