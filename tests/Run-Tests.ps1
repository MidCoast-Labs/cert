#Requires -Version 7.2
<#
.SYNOPSIS
    Offline tests for CERT: no Proxmox, no guests. Proxmox is a fake that
    records calls, so the snapshot and revert sequences can be checked.

.PARAMETER LabRoot
    A midcoast-labs clone (its lab.yaml, site.example.yaml, Lab.Inventory and
    validation catalog are used to build a fake lab).

.EXAMPLE
    ./tests/Run-Tests.ps1 -LabRoot ../midcoast-labs
#>
[CmdletBinding()]
param([Parameter(Mandatory)] [string] $LabRoot)
$ErrorActionPreference = 'Stop'
# The lab follows MIDCOAST_LAB_SITE when it's set; the tests use the fake lab's own site\ folder.
$env:MIDCOAST_LAB_SITE = $null
$certRoot = Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $certRoot 'src/Cert/Cert.psm1') -Force -DisableNameChecking
$cert = Get-Module Cert

$script:failed = 0; $script:passed = 0
function Assert([string] $Name, [scriptblock] $Test) {
    try {
        if (& $Test) { $script:passed++; Write-Host "  ok    $Name" }
        else { $script:failed++; Write-Host "  FAIL  $Name" -ForegroundColor Red }
    } catch { $script:failed++; Write-Host "  FAIL  $Name : $($_.Exception.Message)" -ForegroundColor Red }
}
function Assert-Throws([string] $Name, [scriptblock] $Test, [string] $Like = '*') {
    try { & $Test; $script:failed++; Write-Host "  FAIL  $Name (no error)" -ForegroundColor Red }
    catch { if ($_.Exception.Message -like $Like) { $script:passed++; Write-Host "  ok    $Name" } else { $script:failed++; Write-Host "  FAIL  $Name : $($_.Exception.Message)" -ForegroundColor Red } }
}

# ── A fake lab on disk ────────────────────────────────────────────────────
$tmp = Join-Path ([IO.Path]::GetTempPath()) "cert-tests-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
$lab = Join-Path $tmp 'lab'
foreach ($d in 'inventory', 'site', 'platform/modules/Lab.Inventory', 'platform/validation') { New-Item -ItemType Directory -Path (Join-Path $lab $d) -Force | Out-Null }
Copy-Item (Join-Path $LabRoot 'inventory/lab.yaml') (Join-Path $lab 'inventory/lab.yaml')
Copy-Item (Join-Path $LabRoot 'inventory/site.example.yaml') (Join-Path $lab 'site/site.yaml')
Copy-Item (Join-Path $LabRoot 'platform/modules/Lab.Inventory/Lab.Inventory.psm1') (Join-Path $lab 'platform/modules/Lab.Inventory/')
Copy-Item (Join-Path $LabRoot 'platform/validation/catalog.psd1') (Join-Path $lab 'platform/validation/')
@'
instances:
- name: DC-261101-00
  role: DC
  sequence: '00'
  build_date: '261101'
  slot: A
  vmid: 100
  ipv4: 10.50.10.10
  state: active
- name: DC-261101-01
  role: DC
  sequence: '01'
  build_date: '261101'
  slot: B
  vmid: 101
  ipv4: 10.50.10.11
  state: active
- name: MGMT-261102-00
  role: MGMT
  sequence: '00'
  build_date: '261102'
  slot: B
  vmid: 121
  ipv4: 10.50.10.31
  state: active
- name: W11-261103-00
  role: W11
  sequence: '00'
  build_date: '261103'
  vmid: 140
  ipv4: 10.50.10.40
  state: active
templates: []
'@ | Set-Content (Join-Path $lab 'site/instances.yaml')

$cfgPath = Join-Path $tmp 'cert.config.yaml'
@"
lab_repo: $lab
runs_path: $(Join-Path $tmp 'runs')
lock_path: $(Join-Path $tmp 'CERT.lock')
snapshot:
  max_sets: 5
"@ | Set-Content $cfgPath

Write-Host 'Config and lab'
$config = Get-CertConfig -Path $cfgPath
Assert 'local config overrides a default' { $config.snapshot.max_sets -eq 5 }
Assert 'defaults kept beside an override' { $config.snapshot.include_ram -eq $true -and $config.snapshot.storage_warn_percent -eq 80 }
Assert 'arrays come from the defaults' { @($config.assessor.allow) -contains 'winrm-http' }
$L = Get-CertLab -Config $config
Assert 'lab resolves through the lab''s own Lab.Inventory' { $L.Inventory.identity.active_directory.domain -eq 'ad.example.com' -and $L.Inventory.proxmox.node -eq 'pve01' }
Assert 'ledger read' { @($L.Instances).Count -eq 4 }
Assert 'ledger hash ignores line endings' { $L.LedgerHash -eq (Get-CertTextHash -Text ((Get-Content (Join-Path $lab 'site/instances.yaml') -Raw) -replace "`n", "`r`n")) }
Assert 'compatibility of the lab this CERT targets' { (Test-CertLabCompatibility -Lab $L).Ok }
Assert 'another major is refused' { -not (Test-CertLabCompatibility -Lab ([pscustomobject]@{ Version = '2.0'; Release = 'x' })).Ok }
Assert 'another minor warns' { $c = Test-CertLabCompatibility -Lab ([pscustomobject]@{ Version = '1.7'; Release = 'x' }); $c.Ok -and $c.Message -like '*Expected to work*' }

# The site's files: site\ (LAB-261128-00), or inventory\ in the old layout.
# Each case is a copy of the fake lab in its own folder.
function New-ScratchLab([string] $Name) {
    $d = Join-Path $tmp $Name
    Copy-Item $lab $d -Recurse
    $c = Merge-CertObject -Base $config -Overlay ([pscustomobject]@{ lab_repo = $d })
    @{ Root = $d; Config = $c }
}
$old = New-ScratchLab 'lab-old-layout'
Move-Item (Join-Path $old.Root 'site/site.yaml') (Join-Path $old.Root 'inventory/site.yaml')
Move-Item (Join-Path $old.Root 'site/instances.yaml') (Join-Path $old.Root 'inventory/instances.yaml')
Assert 'the old inventory\ layout still resolves, same ledger hash' {
    $x = Get-CertLab -Config $old.Config 3>$null
    $x.LedgerPath -eq (Join-Path $old.Root 'inventory/instances.yaml') -and $x.LedgerHash -eq $L.LedgerHash -and $x.Site -eq $L.Site
}
Assert 'the new layout reads site\' { $L.LedgerPath -eq (Join-Path $lab 'site/instances.yaml') }
$both = New-ScratchLab 'lab-two-sites'
Copy-Item (Join-Path $both.Root 'site/site.yaml') (Join-Path $both.Root 'inventory/site.yaml')
Assert-Throws 'two site.yaml files: refused with the lab''s message' { Get-CertLab -Config $both.Config } -Like 'Two site.yaml files*'
$noLedger = New-ScratchLab 'lab-no-ledger'
Remove-Item (Join-Path $noLedger.Root 'site/instances.yaml')
Assert-Throws 'no ledger: names the file and the site folder' { Get-CertLab -Config $noLedger.Config } -Like "Site file not found: *instances.yaml*LAB-261128-00*"
# Back to the fake lab's own Lab.Inventory for the rest.
$L = Get-CertLab -Config $config
$as = Get-CertAssessor -Config $config -Lab $L
Assert 'by default the fixer works on MGMT' { $as.IsMgmt -and $as.Address -eq '10.50.10.31' -and -not $as.Fallback }
$cfgW11 = Merge-CertObject -Base $config -Overlay ([pscustomobject]@{ assessor = [pscustomobject]@{ role = 'W11' } })
Assert 'assessor.role W11 picks the active W11' { $x = Get-CertAssessor -Config $cfgW11 -Lab $L; $x.Address -eq '10.50.10.40' -and -not $x.IsMgmt }
$Lnow11 = Get-CertLab -Config $config; $Lnow11.Instances = @($Lnow11.Instances | Where-Object role -ne 'W11')
Assert 'no W11: falls back to MGMT, and says so' { $x = Get-CertAssessor -Config $cfgW11 -Lab $Lnow11; $x.IsMgmt -and $x.Fallback }
$cfgAddr = Merge-CertObject -Base $config -Overlay ([pscustomobject]@{ assessor = [pscustomobject]@{ address = '10.50.10.77' } })
Assert 'a fixed address is used as given' { $x = Get-CertAssessor -Config $cfgAddr -Lab $L; $x.Address -eq '10.50.10.77' -and -not $x.IsMgmt }
$members = & $cert { param($c, $l) Get-CertSnapshotSetMembers -Config $c -Lab $l } $config $L
Assert 'the 1.6 per-site tag comes from the inventory' { (Get-CertLabTag -Lab $L) -eq 'midcoast-lab-example-lab' }
Assert 'snapshot set: every active VM except MGMT' { (@($members.name) -join ',') -eq 'DC-261101-00,DC-261101-01,W11-261103-00' }
$cfgNoMgmt = Merge-CertObject -Base $config -Overlay ([pscustomobject]@{ snapshot = [pscustomobject]@{ exclude_roles = @('W11') } })
$members2 = & $cert { param($c, $l) Get-CertSnapshotSetMembers -Config $c -Lab $l } $cfgNoMgmt $L
Assert 'MGMT stays out even when exclude_roles forgets it' { @($members2.name) -notcontains 'MGMT-261102-00' -and @($members2.name) -notcontains 'W11-261103-00' }

Write-Host 'Targets'
$mgmtTarget = [pscustomobject]@{ targets = @([pscustomobject]@{ name = 'victim'; select = 'role:MGMT' }) }
Assert-Throws 'a module can never target MGMT' { Resolve-CertTargets -Config $config -Lab $L -Manifest $mgmtTarget } "*isn't in the snapshot set*"
$dcTarget = [pscustomobject]@{ targets = @([pscustomobject]@{ name = 'all'; select = 'all-dcs' }) }
Assert 'all-dcs resolves to both DCs' { @((Resolve-CertTargets -Config $config -Lab $L -Manifest $dcTarget)['all']).Count -eq 2 }

Write-Host 'Versions and requirements'
Assert '1.5 = 1.5.0' { (Compare-CertVersion '1.5' '1.5.0') -eq 0 }
Assert '0.10 > 0.9' { (Compare-CertVersion '0.10' '0.9') -eq 1 }
Assert '>=0.1 met by 0.1.0' { Test-CertRequirement '>=0.1' '0.1.0' }
Assert '>=1.6 not met by 1.5' { -not (Test-CertRequirement '>=1.6' '1.5') }
Assert-Throws 'only >= is supported' { Test-CertRequirement '~1.5' '1.5' } '*Unsupported*'

Write-Host 'Modules'
$mods = @(Get-CertModules -Config $config -LabRoot $lab)
Assert 'seven built-in modules, all valid' { $mods.Count -eq 7 -and @($mods | Where-Object { -not $_.Valid }).Count -eq 0 }
$bad = Join-Path $tmp 'bad/Bad_Module'
New-Item -ItemType Directory -Path $bad -Force | Out-Null
@'
id: other-name
version: 1.0
name: x
summary: x
category: Weather
difficulty: 9
destructive: maybe
requires: { cert: "~0.1" }
targets:
  - { name: v, select: the-big-one }
engagement: { access: root, briefing: ../etc/passwd }
expected_failures: [repl-1, ZZZ-999]
break: break.sh
solution: solution.md
'@ | Set-Content (Join-Path $bad 'module.yaml')
Set-Content (Join-Path $bad 'break.sh') 'echo'
$p = @(Test-CertManifest -Manifest (Read-CertYaml (Join-Path $bad 'module.yaml')) -Folder $bad -Catalog (Get-CertLabCatalogIds -LabRoot $lab))
foreach ($want in "id 'other-name' must match", "version '", "category 'Weather'", 'difficulty', 'destructive', 'authors', "requires.cert: Unsupported", 'requires.lab is required',
                  "select 'the-big-one'", "engagement.access 'root'", 'a file name in the module folder', "'break.sh' must be a .ps1", "solution file 'solution.md' is missing", "'repl-1': a validation ID", "'ZZZ-999' isn't in the lab's validation catalog") {
    Assert "rejects: $want" { @($p | Where-Object { $_ -like "*$want*" }).Count -gt 0 }.GetNewClosure()
}
$broken = Join-Path $tmp 'parse/parse-error'
New-Item -ItemType Directory -Path $broken -Force | Out-Null
Copy-Item (Join-Path $certRoot 'modules/gpo-deleted/*') $broken
(Get-Content (Join-Path $broken 'module.yaml') -Raw).Replace('id: gpo-deleted', 'id: parse-error') | Set-Content (Join-Path $broken 'module.yaml')
Set-Content (Join-Path $broken 'break.ps1') 'param($Context) if ( {'
Assert 'a script that does not parse is a problem' { @(Test-CertManifest -Manifest (Read-CertYaml (Join-Path $broken 'module.yaml')) -Folder $broken) -like 'break.ps1: line*' }
Set-Content (Join-Path $broken 'break.ps1') @'
param($Context)
Invoke-CertTarget -Context $Context -Instance $x -ArgumentList (, $names), (, $more) -ScriptBlock { param($A, $B) }
Invoke-CertTarget -Context $Context -Instance $x -ArgumentList (, $names) -ScriptBlock { param($A) }
Invoke-CertTarget -Context $Context -Instance $x -ArgumentList $names, $more -ScriptBlock { param($A, $B) }
'@
$nested = @(Test-CertManifest -Manifest (Read-CertYaml (Join-Path $broken 'module.yaml')) -Folder $broken | Where-Object { $_ -like '*array inside an array*' })
Assert 'one of several arguments wrapped as (, $x) is a problem; a lone one is not' { $nested.Count -eq 2 -and @($nested -like 'break.ps1: line 2:*').Count -eq 2 }

Write-Host 'Module list (menu)'
$words = { param($s) @($s -split '\s+' | Where-Object { $_ }) -join ' ' }
$joined = { param($rows) (@($rows | ForEach-Object { if ($_.Kind -eq 'Row') { $_.Text.Substring($_.SummaryAt) } else { $_.Text.Trim() } }) -join ' ') }
# Width 120, built-in modules: the summary in its own column.
$l120 = @(Format-CertModuleList -Modules $mods -Width 120 -Heading)
$col = $l120[0].SummaryAt
Assert 'width 120: no line is longer than 119' { $l120.Count -gt $mods.Count -and @($l120 | Where-Object { $_.Text.Length -gt 119 }).Count -eq 0 }
Assert 'width 120: one Heading, first, ending in SUMMARY' { @($l120 | Where-Object Kind -eq 'Heading').Count -eq 1 -and $l120[0].Kind -eq 'Heading' -and $l120[0].Text -match '^  MODULE\s+VERSION\s+CATEGORY\s+DIFF\s+SUMMARY$' -and $l120[0].Text.IndexOf('SUMMARY') -eq $col }
Assert 'width 120: one Row per module, no cert/ prefix' { @($l120 | Where-Object Kind -eq 'Row').Count -eq $mods.Count -and @($l120 | Where-Object Text -like '*cert/*').Count -eq 0 }
Assert 'width 120: every Row has its summary starting at the SUMMARY column' { @($l120 | Where-Object { $_.Kind -eq 'Row' -and ($_.SummaryAt -ne $col -or $_.Text[$col - 1] -ne ' ' -or $_.Text[$col] -eq ' ') }).Count -eq 0 }
Assert 'width 120: Summary and Problem lines have only spaces before the SUMMARY column' { @($l120 | Where-Object { $_.Kind -in 'Summary', 'Problem' -and ($_.Text.Length -le $col -or $_.Text.Substring(0, $col).Trim() -or $_.Text[$col] -eq ' ') }).Count -eq 0 }
Assert 'width 120: every summary is shown whole' {
    $all = @($l120 | Where-Object Kind -ne 'Heading')
    $groups = @(); $cur = @(); foreach ($l in $all) { if ($l.Kind -eq 'Blank') { $groups += , $cur; $cur = @() } else { $cur += $l } }; $groups += , $cur
    $groups.Count -eq $mods.Count -and @(for ($k = 0; $k -lt $mods.Count; $k++) { if ((& $joined $groups[$k]) -ne (& $words $mods[$k].Summary)) { $k } }).Count -eq 0
}
Assert 'width 120: a Blank between modules, none at the end' { @($l120 | Where-Object Kind -eq 'Blank').Count -eq ($mods.Count - 1) -and $l120[-1].Kind -ne 'Blank' -and @(for ($k = 1; $k -lt $l120.Count; $k++) { if ($l120[$k].Kind -eq 'Row' -and $l120[$k - 1].Kind -notin 'Blank', 'Heading') { $k } }).Count -eq 0 }
Assert 'without -Heading: no Heading line' { @(Format-CertModuleList -Modules $mods -Width 120 | Where-Object Kind -eq 'Heading').Count -eq 0 }
# Width 80: too narrow for a summary column, so the stacked layout.
$list80 = @(Format-CertModuleList -Modules $mods -Width 80 -Heading)
Assert 'width 80: the stacked layout, no line longer than 79' { @($list80 | Where-Object { $_.Text.Length -gt 79 }).Count -eq 0 -and $list80[0].Text -notlike '*SUMMARY*' -and @($list80 | Where-Object { $_.Kind -eq 'Summary' -and $_.Text -notmatch '^      \S' }).Count -eq 0 -and @($list80 | Where-Object { $_.Kind -eq 'Row' -and $_.Text -notmatch '^  \S.*\s\d$' }).Count -eq 0 }
Assert 'width 80: every summary is shown whole, indented 6' { $all = ($list80 | Where-Object Kind -eq 'Summary' | ForEach-Object { $_.Text.Trim() }) -join ' '; @($mods | Where-Object { $all -notlike "*$(& $words $_.Summary)*" }).Count -eq 0 }
$long = ('word ' * 19) + 'final'   # 100 characters
$one = [pscustomobject]@{ Id = 'long-summary'; Version = '1.0.0'; Category = 'Other'; Difficulty = 2; Summary = $long; Source = 'extra'; Problems = @() }
$ll = @(Format-CertModuleList -Modules @($one) -Width 40)
Assert 'a 100-character summary wraps at a space and loses no words' { $long.Length -eq 100 -and $ll.Count -ge 4 -and @($ll[1..($ll.Count - 1)] | Where-Object { $_.Kind -ne 'Summary' -or $_.Text.Length -gt 39 -or $_.Text -notmatch '^      \S.*\S$' }).Count -eq 0 -and ((@($ll[1..($ll.Count - 1)].Text | ForEach-Object { $_.Trim() }) -join ' ') -eq $long) }
Assert 'a module from another source shows (from <source>)' { $ll[0].Kind -eq 'Row' -and $ll[0].Text -eq '  long-summary (from extra)  1.0.0    Other     2' }
$lw = @(Format-CertModuleList -Modules @($one) -Width 120)
Assert 'wide: a long summary wraps inside its column and loses no words' { $c = $lw[0].SummaryAt; $c -gt 0 -and $lw.Count -ge 2 -and @($lw | Where-Object { $_.Text.Length -gt 119 }).Count -eq 0 -and @($lw[1..($lw.Count - 1)] | Where-Object { $_.Kind -ne 'Summary' -or $_.Text.Substring(0, $c).Trim() }).Count -eq 0 -and (& $joined $lw) -eq $long }
$sick = [pscustomobject]@{ Id = 'sick'; Version = '?'; Category = ''; Difficulty = 0; Summary = ''; Source = 'cert'; Problems = @('category ''Weather'': one of ActiveDirectory, DNS, GroupPolicy, Replication, Time, Identity, Other', 'difficulty: 1 to 5') }
$sl = @(Format-CertModuleList -Modules @($sick) -Width 60)
Assert 'a module with problems lists them, wrapped and marked' { $p = @($sl | Where-Object IsProblem); $p.Count -ge 3 -and @($p | Where-Object Kind -ne 'Problem').Count -eq 0 -and @($p | Where-Object { $_.Text -like '      problem: *' }).Count -eq 2 -and @($p | Where-Object { $_.Text.Length -gt 59 }).Count -eq 0 -and -not $sl[0].IsProblem -and $sl[0].Kind -eq 'Row' -and $sl[0].Text -match '\s\?$' }
$sw = @(Format-CertModuleList -Modules @($mods[0], $sick) -Width 120)
Assert 'wide: problems wrap in the summary column' { $c = $sw[0].SummaryAt; $p = @($sw | Where-Object Kind -eq 'Problem'); $p.Count -ge 2 -and @($p | Where-Object { $_.Text.Length -gt 119 -or $_.Text.Substring(0, $c).Trim() }).Count -eq 0 -and @($p | Where-Object { $_.Text.Substring($c) -like 'problem: *' }).Count -eq 2 }
$many = @(1..12 | ForEach-Object { [pscustomobject]@{ Id = "m$_"; Version = '1.0.0'; Category = 'DNS'; Difficulty = 1; Summary = "Module $_"; Source = 'cert'; Problems = @() } })
$nall = @(Format-CertModuleList -Modules $many -Width 120 -Numbered -Heading)
$nl = @($nall | Where-Object Kind -eq 'Row')
Assert 'numbered: 1..n in order, each against its own module, ids lined up under MODULE' { $mc = $nall[0].Text.IndexOf('MODULE'); $nl.Count -eq 12 -and $mc -eq 6 -and @(for ($k = 0; $k -lt 12; $k++) { if ($nl[$k].Text -notmatch "^\s*$($k + 1)\. m$($k + 1)\s") { $k } }).Count -eq 0 -and @($nl | Where-Object { $_.Text.IndexOf('m') -ne $mc }).Count -eq 0 }
Assert 'nothing to list, nothing returned' { @(Format-CertModuleList -Modules @() -Width 80 -Heading).Count -eq 0 }

Write-Host 'Options and fixtures'
Assert 'existing modules are scenarios with no options' { @($mods | Where-Object { $_.Id -ne 'password-pool' -and ($_.Kind -ne 'scenario' -or @($_.Manifest.options | Where-Object { $_ }).Count) }).Count -eq 0 }
$gpo = @($mods | Where-Object Id -eq 'gpo-deleted')[0]
$gp = Get-CertModulePlan -Module $gpo
Assert 'a module without options: an empty plan, no errors' { $gp.Options.Count -eq 0 -and $gp.Errors.Count -eq 0 -and $gp.Summary.Count -eq 0 }
Assert 'an option a module does not have is refused' { @((Get-CertModulePlan -Module $gpo -Options @{ total = 5 }).Errors -like "*has no option 'total'*").Count -eq 1 }
$intOpt = [pscustomobject]@{ name = 'total'; type = 'int'; min = 1; max = 5000 }
Assert 'int option: text is converted' { (ConvertTo-CertOptionValue -Option $intOpt -Value ' 42 ') -eq 42 }
Assert-Throws 'int option: not a number' { ConvertTo-CertOptionValue -Option $intOpt -Value 'lots' } '*whole number*'
Assert-Throws 'int option: out of range' { ConvertTo-CertOptionValue -Option $intOpt -Value 5001 } '*1 to 5000*'
Assert 'bool option: yes/no' { (ConvertTo-CertOptionValue -Option ([pscustomobject]@{ name = 'b'; type = 'bool' }) -Value 'Yes') -eq $true -and (ConvertTo-CertOptionValue -Option ([pscustomobject]@{ name = 'b'; type = 'bool' }) -Value 'n') -eq $false }
Assert 'empty input means not set' { $null -eq (ConvertTo-CertOptionValue -Option $intOpt -Value '') }
$optMod = Join-Path $tmp 'opts/opt-module'
New-Item -ItemType Directory -Path $optMod -Force | Out-Null
Copy-Item (Join-Path $certRoot 'modules/gpo-deleted/*') $optMod
$y = (Get-Content (Join-Path $optMod 'module.yaml') -Raw).Replace('id: gpo-deleted', 'id: opt-module')
Set-Content (Join-Path $optMod 'module.yaml') ($y + @'

options:
  - { name: Bad-Name, prompt: x, type: int }
  - { name: count, prompt: How many, type: int, default: 9, min: 1, max: 5 }
  - { name: count, prompt: again, type: int }
  - { name: colour, prompt: true, type: text }
  - { name: flag, prompt: '', type: bool, min: 1 }
options_check: missing.ps1
'@)
$op = @(Test-CertManifest -Manifest (Read-CertYaml (Join-Path $optMod 'module.yaml')) -Folder $optMod)
foreach ($want in "option name 'Bad-Name'", "option 'count' default: count must be 1 to 5", "option 'count' is listed twice", "option 'colour' type 'text'", "option 'flag' prompt", "option 'flag' min: only for type int", "options_check file 'missing.ps1' is missing") {
    Assert "rejects: $want" { @($op | Where-Object { $_ -like "*$want*" }).Count -gt 0 }.GetNewClosure()
}
$fixMod = Join-Path $tmp 'fix/fix-module'
New-Item -ItemType Directory -Path $fixMod -Force | Out-Null
Copy-Item (Join-Path $certRoot 'modules/gpo-deleted/*') $fixMod
$fy = (Get-Content (Join-Path $fixMod 'module.yaml') -Raw).Replace('id: gpo-deleted', 'id: fix-module') -replace '(?m)^verify:.*$', ''
Set-Content (Join-Path $fixMod 'module.yaml') ("kind: fixture`n" + $fy)
$fp = @(Test-CertManifest -Manifest (Read-CertYaml (Join-Path $fixMod 'module.yaml')) -Folder $fixMod -Catalog (Get-CertLabCatalogIds -LabRoot $lab))
Assert 'a fixture without verify is refused' { @($fp -like '*a fixture needs verify*').Count -eq 1 }
Assert 'a fixture with expected_failures is refused' { @($fp -like '*a fixture has no expected_failures*').Count -eq 1 }
Set-Content (Join-Path $fixMod 'module.yaml') ("kind: puzzle`n" + $fy)
Assert 'an unknown kind is refused' { @(Test-CertManifest -Manifest (Read-CertYaml (Join-Path $fixMod 'module.yaml')) -Folder $fixMod) -like "*kind 'puzzle'*" }
Set-Content (Join-Path $fixMod 'module.yaml') ($fy -replace '(?m)^expected_failures:\s*\n(\s+-.*\n)+', "expected_failures: []`n")
Assert 'scenario rule unchanged: no expected_failures and no verify is refused' { @(Test-CertManifest -Manifest (Read-CertYaml (Join-Path $fixMod 'module.yaml')) -Folder $fixMod) -like '*expected_failures or verify*' }

$pool = @($mods | Where-Object Id -eq 'password-pool')[0]
Assert 'password-pool is a valid fixture' { $pool.Valid -and $pool.Kind -eq 'fixture' }
$pp = Get-CertModulePlan -Module $pool -Lab $L
Assert 'defaults fill in: 50 users, 10/15/15, no seed' { $pp.Errors.Count -eq 0 -and $pp.Options.total -eq 50 -and $pp.Options.locked_percent -eq 10 -and $pp.Options.expired_percent -eq 15 -and $pp.Options.must_change_percent -eq 15 -and $pp.Options.never_expires_percent -eq 0 -and $null -eq $pp.Options.seed }
Assert 'the summary names the pool OU from the inventory' { @($pp.Summary -like "*OU=PasswordPool,OU=People,DC=ad,DC=example,DC=com*").Count -eq 1 }
Assert 'the summary gives the counts: 34 normal, 8 expired, 8 must change, 5 locked' { @($pp.Summary -like '*50: 34 normal*8 expired, 8 change at next logon*').Count -eq 1 -and @($pp.Summary -like '*5 locked out*').Count -eq 1 }
Assert 'options_check: expired + must change over 100% is refused' { @((Get-CertModulePlan -Module $pool -Options @{ expired_percent = 60; must_change_percent = 50 }).Errors -like '*110%*').Count -eq 1 }
Assert 'options_check: never expires counted in that 100% too' { @((Get-CertModulePlan -Module $pool -Options @{ expired_percent = 50; must_change_percent = 40; never_expires_percent = 20 }).Errors -like '*never expires is 110%*').Count -eq 1 }
Assert 'options_check: cannot-change needs users who are not must-change' { @((Get-CertModulePlan -Module $pool -Options @{ total = 10; expired_percent = 0; must_change_percent = 100; cannot_change_percent = 10 }).Errors -like '*Cannot change password*').Count -eq 1 }
Assert 'a range error is reported before options_check runs' { $e = @((Get-CertModulePlan -Module $pool -Options @{ total = 0 }).Errors); $e.Count -eq 1 -and $e[0] -like 'total must be 1 to 5000*' }
Assert-Throws 'Start-CertRun refuses invalid options before anything else' { Start-CertRun -Config $config -Lab $L -Module $pool -Options @{ total = 9999 } } "*options aren't valid, so nothing was done*"
Assert-Throws 'Start-CertRun refuses a blind fixture' { Start-CertRun -Config $config -Lab $L -Module $pool -Blind } '*is a fixture*blind*'

Write-Host 'Runs without a snapshot: the manifest'
Assert 'password-pool may run without a snapshot (cleanup: cleanup.ps1)' { (Get-CertModuleCleanup $pool.Manifest) -eq 'cleanup.ps1' -and (Test-Path (Join-Path $pool.Path 'cleanup.ps1')) }
Assert 'a module without cleanup has none' { $null -eq (Get-CertModuleCleanup $gpo.Manifest) }
$cleanScen = Join-Path $tmp 'clean/clean-scenario'
New-Item -ItemType Directory -Path $cleanScen -Force | Out-Null
Copy-Item (Join-Path $certRoot 'modules/gpo-deleted/*') $cleanScen
Set-Content (Join-Path $cleanScen 'module.yaml') ((Get-Content (Join-Path $certRoot 'modules/gpo-deleted/module.yaml') -Raw).Replace('id: gpo-deleted', 'id: clean-scenario') + "`ncleanup: cleanup.ps1`n")
$cs = @(Test-CertManifest -Manifest (Read-CertYaml (Join-Path $cleanScen 'module.yaml')) -Folder $cleanScen)
Assert 'cleanup on a scenario is refused' { @($cs -like 'cleanup is for a fixture only*').Count -eq 1 }
Assert 'a missing cleanup.ps1 is refused' { @($cs -like "cleanup file 'cleanup.ps1' is missing").Count -eq 1 }
$cleanFix = Join-Path $tmp 'clean2/password-pool'
New-Item -ItemType Directory -Path $cleanFix -Force | Out-Null
Copy-Item (Join-Path $certRoot 'modules/password-pool/*') $cleanFix
Assert 'the copy is valid as it is' { @(Test-CertManifest -Manifest (Read-CertYaml (Join-Path $cleanFix 'module.yaml')) -Folder $cleanFix).Count -eq 0 }
Set-Content (Join-Path $cleanFix 'module.yaml') ((Get-Content (Join-Path $cleanFix 'module.yaml') -Raw).Replace('destructive: false', 'destructive: true'))
Assert 'cleanup with destructive: true is refused' { @(Test-CertManifest -Manifest (Read-CertYaml (Join-Path $cleanFix 'module.yaml')) -Folder $cleanFix) -like 'cleanup needs destructive: false*' }
Set-Content (Join-Path $cleanFix 'module.yaml') ((Get-Content (Join-Path $cleanFix 'module.yaml') -Raw).Replace('destructive: true', 'destructive: false').Replace('cleanup: cleanup.ps1', 'cleanup: ../cleanup.ps1'))
Assert 'cleanup must be a file in the module folder' { @(Test-CertManifest -Manifest (Read-CertYaml (Join-Path $cleanFix 'module.yaml')) -Folder $cleanFix) -like "cleanup '../cleanup.ps1': a file name*" }
Set-Content (Join-Path $cleanFix 'module.yaml') ((Get-Content (Join-Path $cleanFix 'module.yaml') -Raw).Replace('cleanup: ../cleanup.ps1', 'cleanup: cleanup.ps1'))
Set-Content (Join-Path $cleanFix 'cleanup.ps1') 'param($Context) if ('
Assert 'a cleanup.ps1 that does not parse is a problem' { @(Test-CertManifest -Manifest (Read-CertYaml (Join-Path $cleanFix 'module.yaml')) -Folder $cleanFix) -like 'cleanup.ps1: line*' }
Assert-Throws 'Start-CertRun -NoSnapshot refuses a module without cleanup, before anything else' { Start-CertRun -Config $config -Lab $L -Module $gpo -NoSnapshot } '*has no cleanup script, so it can only run from a snapshot: nothing was done*'
Assert 'and leaves no lock' { -not (Test-Path $config.lock_path) }
Assert 'the summary says how the run can end, and names the flag' { @($pp.Summary -like "*adminDescription 'CERT password-pool <run id>'*").Count -eq 1 -and @($pp.Summary -like 'Ending:*without one, CERT deletes every flagged object*').Count -eq 1 }

Write-Host 'Yes/no answers (the prompt standard)'
foreach ($c in @(@('y', 'yes'), @('Y', 'yes'), @('yes', 'yes'), @('YES', 'yes'), @(' n ', 'no'), @('no', 'no'), @('q', 'back'), @('Q', 'back'))) {
    Assert "answer '$($c[0])' is $($c[1])" { (ConvertFrom-CertAnswer $c[0]) -eq $c[1] }.GetNewClosure()
}
foreach ($t in '', '   ', 'x', 'ye', 'quit', 'nope', 'y n') {
    Assert "answer '$t' is no answer: ask again" { $null -eq (ConvertFrom-CertAnswer $t) }.GetNewClosure()
}
Assert 'no input at all is no answer' { $null -eq (ConvertFrom-CertAnswer $null) }
$panel = Get-Content (Join-Path $certRoot 'Start-Cert.ps1') -Raw
$tk = $null; $pe = $null; $null = [Management.Automation.Language.Parser]::ParseInput($panel, [ref] $tk, [ref] $pe)
Assert 'Start-Cert.ps1 parses' { @($pe).Count -eq 0 }
Assert 'the panel has one standard: no Confirm-Cert, no [y/N]' { $panel -notmatch 'Confirm-Cert' -and $panel -notmatch '\[y/N\]' -and $panel -match 'function Read-CertAnswer' }
Assert 'every Read-CertAnswer is kept and compared, never used as a bool' {
    $calls = @([regex]::Matches($panel, '(?m)^.*\bRead-CertAnswer\b.*$') | ForEach-Object Value | Where-Object { $_ -notmatch 'function Read-CertAnswer' })
    $calls.Count -ge 13 -and -not @($calls | Where-Object { $_ -notmatch '^\s*\$a = Read-CertAnswer' })
}

. (Join-Path $certRoot 'modules/password-pool/pool.ps1')
$plan50 = New-PoolPlan -Options $pp.Options -Seed 7
$byState = @{}; foreach ($u in $plan50.Users) { $byState[$u.State] = 1 + [int] $byState[$u.State] }
Assert 'pool: 50 at the defaults is exactly 34 normal, 8 expired, 8 must change' { $byState.Normal -eq 34 -and $byState.Expired -eq 8 -and $byState.MustChange -eq 8 -and -not $byState.NeverExpires }
Assert 'pool: exactly 5 locked' { @($plan50.Users | Where-Object Locked).Count -eq 5 }
Assert 'pool: normal users spread over the 3/30/180-day tiers' { (@($plan50.Users | Where-Object State -eq 'Normal' | Group-Object Tier | Sort-Object Name | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ',') -eq 'Exp180=11,Exp3=12,Exp30=11' }
Assert 'pool: expired users in their own tier, must-change in Base' { -not @($plan50.Users | Where-Object { ($_.State -eq 'Expired' -and $_.Tier -ne 'Expired') -or ($_.State -eq 'MustChange' -and $_.Tier -ne 'Base') }) }
Assert 'pool: half of those who can sign in get a logon; no must-change user does' { @($plan50.Users | Where-Object LogOn).Count -eq 21 -and -not @($plan50.Users | Where-Object { $_.LogOn -and $_.State -eq 'MustChange' }) }
Assert 'pool: the same seed gives the same plan, another seed another' { ((New-PoolPlan -Options $pp.Options -Seed 7).Users | ConvertTo-Json) -eq ($plan50.Users | ConvertTo-Json) -and ((New-PoolPlan -Options $pp.Options -Seed 8).Users | ConvertTo-Json) -ne ($plan50.Users | ConvertTo-Json) }
$big = New-PoolPlan -Options ([ordered]@{ total = 5000; locked_percent = 10; expired_percent = 15; must_change_percent = 15; never_expires_percent = 5; cannot_change_percent = 20 }) -Seed 1
Assert 'pool: 5000 users, unique names of 20 characters at most' { @($big.Users.Sam | Sort-Object -Unique).Count -eq 5000 -and ($big.Users.Sam | ForEach-Object Length | Measure-Object -Maximum).Maximum -le 20 }
Assert 'pool: cannot-change users are never must-change; never-expires in Base' { @($big.Users | Where-Object CannotChange).Count -eq 1000 -and -not @($big.Users | Where-Object { $_.CannotChange -and $_.State -eq 'MustChange' }) -and -not @($big.Users | Where-Object { $_.State -eq 'NeverExpires' -and $_.Tier -ne 'Base' }) }
$c1 = Get-PoolCounts -Options ([ordered]@{ total = 1; locked_percent = 0; expired_percent = 50; must_change_percent = 50; never_expires_percent = 0; cannot_change_percent = 0 })
Assert 'pool: rounding never makes more users than asked for' { $c1.Expired + $c1.MustChange + $c1.Normal -eq 1 -and $c1.Normal -eq 0 }

Write-Host 'Updates from a source'
$origin = Join-Path $tmp 'origin.git'; $work = Join-Path $tmp 'work'
& git init --quiet --bare --initial-branch=main $origin
& git clone --quiet $origin $work 2>$null
& git -C $work config user.email t@example.com; & git -C $work config user.name test
New-Item -ItemType Directory -Path (Join-Path $work 'modules') -Force | Out-Null
Copy-Item (Join-Path $certRoot 'modules/gpo-deleted') (Join-Path $work 'modules/') -Recurse
& git -C $work add -A; & git -C $work commit --quiet -m one; & git -C $work push --quiet origin main 2>$null
$cfgSrc = Merge-CertObject -Base $config -Overlay ([pscustomobject]@{ sources = @([pscustomobject]@{ name = 'extra'; url = $origin; ref = 'main' }) })
$sourceRoot = Join-Path $certRoot 'sources/extra'
Remove-Item $sourceRoot -Recurse -Force -ErrorAction SilentlyContinue
try {
    $u = @(Get-CertUpdates -Config $cfgSrc -Source extra)[0]
    Assert 'a new source is reported as not cloned' { $u.State -eq 'not cloned' }
    Install-CertUpdate -Update $u | Out-Null
    Assert 'installing clones it' { Test-Path (Join-Path $sourceRoot 'modules/gpo-deleted/module.yaml') }
    Assert 'its modules join the catalog' { @(Get-CertModules -Config $cfgSrc | Where-Object Key -eq 'extra/gpo-deleted').Count -eq 1 }
    (Get-Content (Join-Path $work 'modules/gpo-deleted/module.yaml') -Raw).Replace('version: 1.0.1', 'version: 1.1.0') | Set-Content (Join-Path $work 'modules/gpo-deleted/module.yaml')
    Copy-Item (Join-Path $certRoot 'modules/dc-time-skew') (Join-Path $work 'modules/') -Recurse
    & git -C $work add -A; & git -C $work commit --quiet -m two; & git -C $work push --quiet origin main 2>$null
    $u = @(Get-CertUpdates -Config $cfgSrc -Source extra)[0]
    Assert 'behind, with the commit listed' { $u.State -eq 'behind' -and @($u.Commits).Count -eq 1 }
    Assert 'updated module shows old and new version' { @($u.Changes | Where-Object { $_.Id -eq 'gpo-deleted' -and $_.From -eq '1.0.1' -and $_.To -eq '1.1.0' }).Count -eq 1 }
    Assert 'new module shows as new' { @($u.Changes | Where-Object { $_.Id -eq 'dc-time-skew' -and $_.Change -eq 'new' }).Count -eq 1 }
    Assert 'fetching changed nothing yet' { (Read-CertYaml (Join-Path $sourceRoot 'modules/gpo-deleted/module.yaml')).version -eq '1.0.1' }
    Add-Content (Join-Path $sourceRoot 'modules/gpo-deleted/solution.md') 'local edit'
    Assert-Throws 'local edits stop an update' { Install-CertUpdate -Update $u } '*local changes*'
    & git -C $sourceRoot checkout --quiet -- .
    Install-CertUpdate -Update $u | Out-Null
    Assert 'fast-forwarded' { (Read-CertYaml (Join-Path $sourceRoot 'modules/gpo-deleted/module.yaml')).version -eq '1.1.0' }
} finally { Remove-Item $sourceRoot -Recurse -Force -ErrorAction SilentlyContinue; Remove-Item (Join-Path $certRoot 'sources') -Force -ErrorAction SilentlyContinue }

Write-Host 'Snapshot and revert sequences (fake Proxmox)'
& $cert { param($t, $p) $script:FakeTag = $t; $script:FakePool = $p } $L.Inventory.proxmox.tag $L.Inventory.proxmox.pool
& $cert {
    $script:PveCalls = [Collections.Generic.List[string]]::new()
    $script:PveSnaps = @{}
    $script:PveState = @{ 100 = 'running'; 101 = 'running'; 140 = 'running' }
    $script:PveLink  = @{ 100 = 'up'; 101 = 'up'; 140 = 'up' }
    $script:SnapLink = @{}
    $script:PveDesc  = @{}
    function script:Get-CertPveToken { 'fake' }
    function script:Wait-CertPveTask { }
    function script:Invoke-CertPve {
        param($Lab, $Method, $Path, $Body)
        $script:PveCalls.Add("$Method $Path")
        switch -Regex ("$Method $Path") {
            '^GET /cluster/resources' { return @(100, 101, 102, 121, 140 | ForEach-Object { [pscustomobject]@{ vmid = $_; node = 'pve01'; status = $(if ($script:PveState[$_] -eq 'stopped') { 'stopped' } else { 'running' }); name = @{ 100 = 'DC-261101-00'; 101 = 'DC-261101-01'; 102 = 'DC-261105-00.example-lab'; 121 = 'MGMT-261102-00'; 140 = 'W11-261103-00' }[$_]; tags = $script:FakeTag; pool = $script:FakePool; maxmem = 4GB } }) }
            '^GET /nodes/\w+/qemu/(\d+)/snapshot$' { return @($script:PveSnaps[[int] $Matches[1]] | Where-Object { $_ } | ForEach-Object { [pscustomobject]@{ name = $_; vmstate = 1; snaptime = 1762400000; description = 'ledger=0123456789ab' } }) }
            '^POST /nodes/\w+/qemu/(\d+)/snapshot$' { $script:PveSnaps[[int] $Matches[1]] = @($script:PveSnaps[[int] $Matches[1]]) + $Body.snapname; $script:SnapLink[[int] $Matches[1]] = $script:PveLink[[int] $Matches[1]]; return 'UPID:pve01:x' }
            '^GET /nodes/\w+/qemu/(\d+)/config$' { $l = if ($script:PveLink[[int] $Matches[1]] -eq 'down') { ',link_down=1' } else { '' }; return [pscustomobject]@{ net0 = "virtio=BC:24:11:00:00:01,bridge=vmbr2$l"; description = $script:PveDesc[[int] $Matches[1]] } }
            '^PUT /nodes/\w+/qemu/(\d+)/config$' {
                $id = [int] $Matches[1]
                if ($Body.ContainsKey('net0')) { $script:PveLink[$id] = if ($Body.net0 -match 'link_down=1') { 'down' } else { 'up' } }
                if ($Body.ContainsKey('description')) { $script:PveDesc[$id] = $Body.description }
                if ($Body.delete -eq 'description') { $script:PveDesc.Remove($id) }
                return $null
            }
            '^POST /nodes/\w+/qemu/(\d+)/snapshot/[^/]+/rollback' { $script:PveState[[int] $Matches[1]] = 'running'; $script:PveLink[[int] $Matches[1]] = $script:SnapLink[[int] $Matches[1]]; return 'UPID:pve01:x' }
            '^DELETE /nodes/\w+/qemu/(\d+)/snapshot/(.+)$' { $script:PveSnaps[[int] $Matches[1]] = @($script:PveSnaps[[int] $Matches[1]] | Where-Object { $_ -ne $Matches[2] }); return 'UPID:pve01:x' }
            '^POST /nodes/\w+/qemu/(\d+)/status/(\w+)' { $script:PveState[[int] $Matches[1]] = @{ suspend = 'paused'; resume = 'running'; stop = 'stopped'; start = 'running' }[$Matches[2]]; return 'UPID:pve01:x' }
            '^GET /nodes/\w+/qemu/(\d+)/status/current' { $s = $script:PveState[[int] $Matches[1]]; return [pscustomobject]@{ status = if ($s -eq 'stopped') { 'stopped' } else { 'running' }; qmpstatus = $s } }
            '^GET /nodes/\w+/storage/[^/]+/status$' { return [pscustomobject]@{ used = [long] 918055550976; total = [long] 1836111101952 } }
            default { throw "fake Proxmox: unexpected $Method $Path" }
        }
    }
}
$vms = foreach ($i in $members) { [pscustomobject]@{ Instance = $i; Vm = (Get-CertPveVm -Lab $L -VmId ([int] $i.vmid)) } }
# Lab release LAB-261204-03 names new VMs <hostname>.<site slug> on Proxmox and
# records that as display_name in the ledger; older VMs keep the hostname.
$dotted = [pscustomobject]@{ name = 'DC-261105-00'; display_name = 'DC-261105-00.example-lab'; role = 'DC'; vmid = 102; state = 'active' }
Assert 'a VM named <hostname>.<site slug>, as the ledger records it, is accepted' { (& $cert { param($l, $i) Assert-CertLabVm -Lab $l -Instance $i } $L $dotted).VmId -eq 102 }
Assert 'a VM named its hostname (no display_name in the ledger) is accepted' { (& $cert { param($l, $i) Assert-CertLabVm -Lab $l -Instance $i } $L $members[0]).VmId -eq 100 }
$otherSuffix = [pscustomobject]@{ name = 'DC-261105-00'; display_name = 'DC-261105-00.other-lab'; role = 'DC'; vmid = 102; state = 'active' }
Assert-Throws 'a VM whose suffix differs from the ledger''s display_name is refused' { & $cert { param($l, $i) Assert-CertLabVm -Lab $l -Instance $i } $L $otherSuffix } '*named DC-261105-00.example-lab on Proxmox*not touching it*'
$noDisplay = [pscustomobject]@{ name = 'DC-261105-00'; role = 'DC'; vmid = 102; state = 'active' }
Assert-Throws 'a dotted VM name the ledger doesn''t record is refused' { & $cert { param($l, $i) Assert-CertLabVm -Lab $l -Instance $i } $L $noDisplay } '*named DC-261105-00.example-lab on Proxmox, but the ledger says DC-261105-00;*'
$snapName = New-CertSnapshotName -Lab $L -Vms @($vms.Vm)
Assert 'snapshot names: CERT-YYMMDD-HHMM-NN' { $snapName -match '^CERT-\d{6}-\d{4}-00$' }
New-CertSnapshotSet -Config $config -Lab $L -Vms $vms -Name $snapName -Purpose 'test' 6>$null
$calls = @(& $cert { $script:PveCalls })
$ops = @($calls | Where-Object { $_ -match '^(POST|PUT)' } | ForEach-Object { if ($_ -match '^PUT .*/config$') { "link:$(($_ -split '/')[4])" } elseif ($_ -match 'status/(\w+)') { "$($Matches[1]):$(($_ -split '/')[4])" } elseif ($_ -match '/snapshot$') { "snap:$(($_ -split '/')[4])" } })
Assert 'all unplugged before the first snapshot' { ($ops[0..2] -join ',') -eq 'link:100,link:101,link:140' }
Assert 'then each snapshotted, running (never paused)' { ($ops[3..5] -join ',') -eq 'snap:100,snap:101,snap:140' -and -not @($ops | Where-Object { $_ -like 'suspend*' }) }
Assert 'then all plugged back in' { ($ops[6..8] -join ',') -eq 'link:100,link:101,link:140' -and @(& $cert { $script:PveLink.Values } | Where-Object { $_ -ne 'up' }).Count -eq 0 }
Assert 'every snapshot recorded the VM unplugged' { @(& $cert { $script:SnapLink.Values } | Where-Object { $_ -ne 'down' }).Count -eq 0 }
Assert 'storage use of a 1.8 TB pool (past Int32)' { (Get-CertStorageUse -Lab $L -Nodes 'pve01').UsedPercent -eq 50 }
Assert 'MGMT never touched' { -not @($calls | Where-Object { $_ -match '/qemu/121/' -and $_ -notmatch '^GET' }) }
$sets = @(Get-CertSnapshotSets -Lab $L -Members $members)
Assert 'the set is listed once, on three VMs' { $sets.Count -eq 1 -and $sets[0].Count -eq 3 -and $sets[0].Name -eq $snapName }
Assert 'the next name in the same minute is -01' { (New-CertSnapshotName -Lab $L -Vms @($vms.Vm)) -like '*-01' }

& $cert { $script:PveCalls.Clear() }
Restore-CertSnapshotSet -Lab $L -Vms $vms -Name $snapName 6>$null
$calls = @(& $cert { $script:PveCalls } | Where-Object { $_ -match '^POST' })
$firstRollback = [array]::FindIndex([string[]] $calls, [Predicate[string]] { param($c) $c -match '/rollback' })
$lastStop = [array]::FindLastIndex([string[]] $calls, [Predicate[string]] { param($c) $c -match '/status/stop' })
Assert 'every VM stopped before any rollback' { @($calls | Where-Object { $_ -match '/status/stop' }).Count -eq 3 -and $lastStop -lt $firstRollback }
Assert 'every VM rolled back' { @($calls | Where-Object { $_ -match '/rollback' }).Count -eq 3 }
$allCalls = @(& $cert { $script:PveCalls })
$lastRollback = [array]::FindLastIndex([string[]] $allCalls, [Predicate[string]] { param($c) $c -match '/rollback' })
$firstPlug = [array]::FindIndex([string[]] $allCalls, [Predicate[string]] { param($c) $c -match '^PUT .*/config$' })
Assert 'plugged back in only after every rollback' { $firstPlug -gt $lastRollback -and @(& $cert { $script:PveLink.Values } | Where-Object { $_ -ne 'up' }).Count -eq 0 }
Assert-Throws 'a VM without the snapshot stops the revert before anything changes' { Restore-CertSnapshotSet -Lab $L -Vms $vms -Name 'CERT-000000-0000-00' } '*has no snapshot*'
Assert-Throws 'only CERT snapshots can be removed' { Remove-CertPveSnapshot -Lab $L -Vm $vms[0].Vm -Name 'before-upgrade' } '*Not a CERT snapshot*'

$openRun = [pscustomobject]@{ id = $snapName; state = 'Broken'; blind = $true; owner = 'tester'; created_utc = '2026-11-23T14:00:00Z'; module = [pscustomobject]@{ id = 'gpo-deleted' }; snapshot = [pscustomobject]@{ name = $snapName }; timeline = @(); updated_utc = $null }
Save-CertRun -Config $config -Run $openRun
& $cert { param($c, $r) Write-CertLock -Config $c -Run $r } $config $openRun
$lockJson = Get-Content $config.lock_path -Raw | ConvertFrom-Json
Assert 'the lock is JSON the lab can read' { $lockJson.run -eq $snapName -and $lockJson.snapshot -eq $snapName -and $lockJson.started }
Assert 'a blind run''s lock hides the scenario' { $lockJson.scenario -eq '(blind run)' }
$noSnapRun = [pscustomobject]@{ id = 'CERT-261130-0400-09'; state = 'Built'; blind = $false; owner = 'tester'; created_utc = '2026-11-30T04:00:00Z'; module = [pscustomobject]@{ id = 'password-pool' }; revert = 'cleanup'; snapshot = $null }
& $cert { param($c, $r) Write-CertLock -Config $c -Run $r } $config $noSnapRun
$lockJson = Get-Content $config.lock_path -Raw | ConvertFrom-Json
Assert 'a run without a snapshot still writes the lock, with no snapshot' { $lockJson.run -eq 'CERT-261130-0400-09' -and $null -eq $lockJson.snapshot -and $lockJson.scenario -eq 'password-pool' }
& $cert { param($c, $r) Write-CertLock -Config $c -Run $r } $config $openRun
Assert 'the open run is found from the JSON lock' { (Get-CertActiveRun -Config $config).id -eq $snapName }
Set-Content -Path $config.lock_path -Value $snapName
Assert 'and from a 0.1 plain lock' { (Get-CertActiveRun -Config $config).id -eq $snapName }
Assert-Throws "an open run's set can't be removed" { Remove-CertSnapshotSet -Config $config -Lab $L -Name $snapName -Confirm:$false } '*belongs to the open run*'
$pf = Test-CertPreflight -Config $config -Lab $L -SkipBaseline
Assert 'pre-flight refuses while a run is open' { -not $pf.Ok -and @($pf.Errors -like '*still open*').Count -eq 1 }
Remove-Item $config.lock_path
Assert 'with no run open, the set can be removed' { (Remove-CertSnapshotSet -Config $config -Lab $L -Name $snapName -Confirm:$false) -like 'Removed*' }

Write-Host 'Reaching guests (fake WinRM)'
$realCreds = & $cert { ${function:Get-CertCredentials} }
& $cert {
    $script:FakeTcp = $false; $script:FakeLogon = $null; $script:FakeMacs = @('', 'BC2411000001')
    function script:Get-CertCredentials { param($Lab) foreach ($u in 'LAB\Administrator', 'LAB\svc-labdeploy') { [pscredential]::new($u, (ConvertTo-SecureString 'x' -AsPlainText -Force)) } }
    function script:Test-Connection { param($TargetName, $TcpPort, $TimeoutSeconds, [switch] $Quiet) $script:FakeTcp }
    function script:New-PSSession { param($ComputerName, $Port, [switch] $UseSSL, $Authentication, $Credential, [ValidateNotNull()] $SessionOption, $ErrorAction) if ($script:FakeLogon) { throw $script:FakeLogon }; [pscustomobject]@{ Fake = $ComputerName } }
    $script:AskedPdc = [Collections.Generic.List[string]]::new()
    function script:Invoke-Command { param($Session, $ScriptBlock, $ArgumentList, $ErrorAction) if ($ScriptBlock.ToString() -match 'Get-NetAdapter') { $script:FakeMacs } elseif ($ScriptBlock.ToString() -match 'PDCEmulator') { $script:AskedPdc.Add($Session.Fake); 'DC-261101-01.lab.test' } elseif ($ScriptBlock.ToString() -match 'ran') { 'ran' } }
    function script:Remove-PSSession { param($Session, $ErrorAction) }
}
$dc0 = $L.Instances | Where-Object name -eq 'DC-261101-00'
$dc1 = $L.Instances | Where-Object name -eq 'DC-261101-01'
$s = Connect-CertGuest -Lab $L -Instance $dc0
$p = Get-CertConnectProblem
Assert 'a port that does not answer: no session, and the reason' { $null -eq $s -and $p -like "1 attempt(s) in * s: 10.50.10.10: port 5986 didn't answer" }
& $cert { $script:FakeTcp = $true; $script:FakeLogon = 'Access is denied.' }
$s = Connect-CertGuest -Lab $L -Instance $dc0
$p = Get-CertConnectProblem
Assert 'a refused logon: each account and the reason' { $null -eq $s -and $p -like '*LAB\Administrator @ 10.50.10.10: Access is denied.*' -and $p -like '*LAB\svc-labdeploy @ 10.50.10.10: Access is denied.*' }
& $cert { $script:FakeLogon = $null; $script:FakeMacs = @('AABBCCDDEEFF') }
$s = Connect-CertGuest -Lab $L -Instance $dc0 3>$null
Assert 'another machine at the address: says whose MAC' { $null -eq $s -and (Get-CertConnectProblem) -like "*answers, but it isn't DC-261101-00: its MACs are AABBCCDDEEFF, not BC2411000001*" }
& $cert { $script:FakeMacs = @('', 'BC2411000001') }
Assert 'the right machine (an adapter without a MAC, like Tailscale, is fine)' { $null -ne (Connect-CertGuest -Lab $L -Instance $dc0) }
Assert 'Invoke-CertTarget takes -TimeoutSeconds (sysvol verify uses it)' { (Invoke-CertTarget -Context ([pscustomobject]@{ Lab = $L }) -Instance $dc0 -TimeoutSeconds 1 -ScriptBlock { 'ran' }) -eq 'ran' }
Assert 'every target answering: how long each took' { (Wait-CertGuests -Lab $L -Instances @($dc0, $dc1) -TimeoutSeconds 0) -match '^DC-261101-00 \d+ s, DC-261101-01 \d+ s$' }
& $cert { $script:FakeTcp = $false }
Assert-Throws "Can't reach says why" { Invoke-CertGuest -Lab $L -Instance $dc0 -TimeoutSeconds 0 -ScriptBlock { 'ran' } } "*Can't reach DC-261101-00*port 5986 didn't answer*"
Assert-Throws 'a target that does not answer stops the wait, with the reason' { Wait-CertGuests -Lab $L -Instances @($dc0) -TimeoutSeconds 0 } "*DC-261101-00 (10.50.10.10) didn't answer*within 0 s*port 5986*"
$modScript = Join-Path $tmp 'module-script.ps1'
Set-Content -Path $modScript -Value @'
param($Context)
"version $(Get-CertVersion)"
Invoke-CertTarget -Context $Context -Instance $Context.Targets.dc -TimeoutSeconds 1 -ScriptBlock { 'ran' }
'@
& $cert { $script:FakeTcp = $true }
$ctx = [pscustomobject]@{ Lab = $L; Targets = [ordered]@{ dc = $dc0 } }
$out = @(Invoke-CertModuleScript -Path $modScript -Context $ctx)
Assert "a module script sees CERT's own state and reaches a guest" { $out[0] -eq "version $(Get-CertVersion)" -and $out[1] -eq 'ran' }
$trap = [Collections.Generic.List[object]]::new()
try { & $cert { param($p, $c) & $p -Context $c } $modScript $ctx 2>$null | ForEach-Object { $trap.Add($_) } } catch { $trap.Add("threw: $($_.Exception.Message)") }
Assert "run from inside the module it would not (the 0.2.5 bug): CERT's state looks empty" { $trap[0] -eq 'version ' -and $trap[1] -like 'threw:*' }
& $cert { $script:FakeTcp = $true; $script:PveState[100] = 'stopped' }
$pdcNow = Get-CertPdcInstance -Lab $L
Assert 'the PDC lookup asks a running DC, not the one switched off' { $pdcNow.name -eq 'DC-261101-01' -and (@(& $cert { $script:AskedPdc }) -join ',') -eq '10.50.10.11' }
& $cert { $script:PveState[100] = 'running'; $script:FakeTcp = $false }
$throwMod = Join-Path $tmp 'throwing-verify'
New-Item -ItemType Directory -Path $throwMod -Force | Out-Null
Set-Content (Join-Path $throwMod 'verify.ps1') "param(`$Context)`nthrow 'no route to the DC'"
$brokenRun = [pscustomobject]@{ id = 'CERT-261123-1854-00'; state = 'Broken'; blind = $false; targets = [pscustomobject]@{}; expected = @(); timeline = @(); updated_utc = $null }
$tm = [pscustomobject]@{ Manifest = [pscustomobject]@{ expected_failures = @(); verify = 'verify.ps1' }; Path = $throwMod }
$took = Test-CertBreak -Config $config -Lab $L -Run $brokenRun -Module $tm 6>$null
Assert "a verify.ps1 that throws doesn't prove the break" { -not $took -and $brokenRun.timeline[-1].detail -like "*couldn't check: verify.ps1 threw: no route to the DC*" }
$failedRun = [pscustomobject]@{ id = 'CERT-261123-1649-00'; state = 'BreakFailed'; blind = $false; timeline = @(); updated_utc = $null }
$timeMod = @($mods | Where-Object Id -eq 'dc-time-skew')[0]
Assert 'a failed break is not checked' { -not (Test-CertBreak -Config $config -Lab $L -Run $failedRun -Module $timeMod 3>$null) -and @($failedRun.timeline).Count -eq 0 }
Assert 'there is no clock to start (cert#6)' { -not (Get-Command Start-CertClock -ErrorAction SilentlyContinue) }
& $cert {
    param($c)
    foreach ($n in 'Test-Connection', 'New-PSSession', 'Invoke-Command', 'Remove-PSSession') { Remove-Item "function:$n" }
    Set-Item function:script:Get-CertCredentials $c
} $realCreds

Write-Host "The engagement account in MGMT's Notes (fake Proxmox)"
& $cert { $script:PveDesc[121] = "Lab MGMT. **Don't** edit by hand." }
$noteRun = [pscustomobject]@{ id = 'CERT-261123-1752-00'; engagement = [pscustomobject]@{ access = 'domain-admin'; account = 'LAB\eng-261123175200'; upn = 'eng-261123175200@example.test'; password = 'Ab3#_*x`y' } }
$where = Set-CertEngagementNote -Lab $L -Run $noteRun
$desc = & $cert { $script:PveDesc[121] }
Assert 'written to MGMT, which says where' { $where -eq 'MGMT-261102-00, Proxmox Notes' }
Assert 'account and password in a code block, after the Notes already there' { $desc.StartsWith("Lab MGMT. **Don't** edit by hand.`n`n--- CERT run CERT-261123-1752-00: begin") -and $desc -match '(?s)```\nAccount:  LAB\\eng-261123175200\n.*Password: Ab3#_\*x`y\n```' }
$null = Set-CertEngagementNote -Lab $L -Run $noteRun
Assert 'written twice, still one block' { ([regex]::Matches((& $cert { $script:PveDesc[121] }), 'CERT run CERT-261123-1752-00: begin')).Count -eq 1 }
Assert "another run's block is left alone" { (Remove-CertNoteBlock -Text "x`n--- CERT run CERT-1: begin (the revert removes this) ---`ny`n--- CERT run CERT-1: end ---" -RunId 'CERT-2') -like '*CERT run CERT-1: end ---' }
Assert 'the revert takes the block out, and only it' { (Clear-CertEngagementNote -Lab $L -Run $noteRun) -like 'removed from MGMT-261102-00*' -and (& $cert { $script:PveDesc[121] }) -eq "Lab MGMT. **Don't** edit by hand." }
Assert 'nothing to take out: no change' { $null -eq (Clear-CertEngagementNote -Lab $L -Run $noteRun) }
& $cert { $script:PveDesc.Remove(121) }
$null = Set-CertEngagementNote -Lab $L -Run $noteRun
$null = Clear-CertEngagementNote -Lab $L -Run $noteRun
Assert 'Notes that were empty are empty again' { -not (& $cert { $script:PveDesc.ContainsKey(121) }) }

Write-Host 'SYSVOL after a revert (fake guests)'
& $cert {
    $script:GuestLog = [Collections.Generic.List[string]]::new()
    $script:Sysvol = @{ 'DC-261101-00' = 2; 'DC-261101-01' = 2 }
    $script:Repl = @{ 'DC-261101-00' = [pscustomobject]@{ Ok = 3; Bad = @(); Left = @() }; 'DC-261101-01' = [pscustomobject]@{ Ok = 3; Bad = @(); Left = @() } }
    function script:Get-CertPdcInstance { param($Lab) @($Lab.Instances | Where-Object name -eq 'DC-261101-00')[0] }
    function script:Invoke-CertGuest {
        param($Lab, $Instance, [scriptblock] $ScriptBlock, [object[]] $ArgumentList = @(), [int] $TimeoutSeconds)
        $t = $ScriptBlock.ToString()
        $n = $Instance.name
        if ($t -match 'Stop-Service DFSR') { $script:GuestLog.Add("stop:$n"); return }
        if ($t -match 'Start-Service DFSR') { $script:GuestLog.Add("start:$n"); return }
        if ($t -match 'msDFSR-Enabled') { $script:GuestLog.Add("sub:$($ArgumentList[0]):$($ArgumentList[1]):$($ArgumentList[2])"); return }
        if ($t -match 'Get-ADReplicationPartnerMetadata') { $script:GuestLog.Add("sync:$n"); return $script:Repl[$n] }
        if ($t -match 'Get-ADUser -Identity \$Sid') { $script:GuestLog.Add("has:$n"); return $script:HasAccount[$n] }
        if ($t -match 'pollad') { $script:Sysvol[$n] = 4; $script:GuestLog.Add("wait:$n"); return 4 }
        return $script:Sysvol[$n]
    }
}
$r = Repair-CertSysvol -Lab $L 6>$null
$log = @(& $cert { $script:GuestLog })
Assert 'stuck SYSVOL: re-synced from the PDC' { $r -like 'SYSVOL re-synced from DC-261101-00*' }
Assert 'stops DFSR everywhere first' { ($log[0..1] -join ',') -eq 'stop:DC-261101-00,stop:DC-261101-01' }
Assert 'PDC marked authoritative, the other disabled, then every DC pulls' { ($log[2..5] -join ',') -eq 'sub:DC-261101-00:False:True,sub:DC-261101-01:False:False,sync:DC-261101-00,sync:DC-261101-01' }
Assert 'PDC back to Normal before the other starts' { [array]::IndexOf([string[]] $log, 'wait:DC-261101-00') -lt [array]::IndexOf([string[]] $log, 'start:DC-261101-01') }
Assert 'the other enabled and waited for' { $log -contains 'sub:DC-261101-01:True:False' -and $log[-1] -eq 'wait:DC-261101-01' }
& $cert { $script:GuestLog.Clear() }
Assert 'healthy SYSVOL: nothing touched' { (Repair-CertSysvol -Lab $L) -like '*already normal*' -and @(& $cert { $script:GuestLog }).Count -eq 0 }
Assert 'replication sync: every DC pulls, and says so' { (Sync-CertDcReplication -Lab $L) -eq 'DC-261101-00: 3 partition(s) pulled | DC-261101-01: 3 partition(s) pulled' -and (@(& $cert { $script:GuestLog }) -join ',') -eq 'sync:DC-261101-00,sync:DC-261101-01' }
& $cert { $script:Repl['DC-261101-00'] = [pscustomobject]@{ Ok = 2; Bad = @('DC=DomainDnsZones: error 8440'); Left = @('DC-261101-01 error 1256') } }
$sr = Sync-CertDcReplication -Lab $L
Assert 'a partition that fails, and a count still standing, are reported' { $sr -like '*DC-261101-00: 2 partition(s) pulled; failed: DC=DomainDnsZones: error 8440; still failing from DC-261101-01 error 1256 |*' }
$L1 = Get-CertLab -Config $config
$L1.Instances = @($L1.Instances | Where-Object name -ne 'DC-261101-01')
Assert 'one DC: nothing to replicate' { (Sync-CertDcReplication -Lab $L1) -like 'single DC*' }
& $cert { $script:Repl['DC-261101-00'] = [pscustomobject]@{ Ok = 3; Bad = @(); Left = @() }; $script:HasAccount = @{ 'DC-261101-00' = $true; 'DC-261101-01' = $true }; $script:GuestLog.Clear() }
Assert 'engagement account on every DC: replicated first, then found on each' { (Confirm-CertEngagementReplicated -Lab $L -Sid 'S-1-5-21-1-2-3-1150' -TimeoutSeconds 0) -like 'on DC-261101-00, DC-261101-01 after*' -and (@(& $cert { $script:GuestLog }) -join ',') -eq 'sync:DC-261101-00,sync:DC-261101-01,has:DC-261101-00,has:DC-261101-01' }
& $cert { $script:HasAccount['DC-261101-01'] = $false }
Assert-Throws 'a DC without it stops the run before the break' { Confirm-CertEngagementReplicated -Lab $L -Sid 'S-1-5-21-1-2-3-1150' -TimeoutSeconds 0 } "*isn't on DC-261101-01*"

Write-Host 'Pre-flight'
$pf = Test-CertPreflight -Config $config -Lab $L -SkipBaseline
Assert 'a healthy fake lab passes' { $pf.Ok }
$L2 = Get-CertLab -Config $config
$L2.Instances[1].state = 'retiring'
$pf = Test-CertPreflight -Config $config -Lab $L2 -SkipBaseline
Assert 'refuses mid-rotation' { -not $pf.Ok -and @($pf.Errors -like '*mid-change*').Count -eq 1 }
$m = @($mods | Where-Object Id -eq 'fsmo-holder-lost')[0]
$L3 = Get-CertLab -Config $config
$L3.Instances = @($L3.Instances | Where-Object name -ne 'DC-261101-01')
$pf = Test-CertPreflight -Config $config -Lab $L3 -Module $m -SkipBaseline
Assert 'refuses a module whose roles are missing' { -not $pf.Ok -and @($pf.Errors -like '*needs 2 active DC*').Count -eq 1 }
$cfgFull = Merge-CertObject -Base $config -Overlay ([pscustomobject]@{ snapshot = [pscustomobject]@{ max_sets = 0 } })
$pf = Test-CertPreflight -Config $cfgFull -Lab $L -SkipBaseline
Assert 'with a snapshot, max_sets counts' { -not $pf.Ok -and @($pf.Errors -like '*snapshot sets already exist*').Count -eq 1 }
$pf = Test-CertPreflight -Config $cfgFull -Lab $L -SkipBaseline -NoSnapshot
Assert 'without one, max_sets, storage and RAM are not checked; the set is still collected' { $pf.Ok -and -not @($pf.Warnings -like '*RAM is included*') -and @($pf.Vms).Count -eq 3 }

Write-Host 'Run records and reports'
$run = [pscustomobject]@{
    id = 'CERT-261106-1830-00'; cert = '0.1.0'; state = 'InProgress'; blind = $false; owner = 'tester'; created_utc = '2026-11-06T18:30:00Z'; updated_utc = $null
    module = [pscustomobject]@{ key = 'cert/gpo-deleted'; id = 'gpo-deleted'; version = '1.0.0'; name = 'GPO deleted'; source = 'cert'; commit = 'abc1234'; path = (Join-Path $certRoot 'modules/gpo-deleted') }
    lab = [pscustomobject]@{ site = 'example-lab'; release = 'LAB-261105-04'; version = '1.5'; ledger_hash = $L.LedgerHash }
    set = @([pscustomobject]@{ name = 'DC-261101-00'; role = 'DC'; vmid = 100; node = 'pve01' })
    targets = [pscustomobject]@{ dc = @('DC-261101-00') }; assessor = $null
    snapshot = [pscustomobject]@{ name = 'CERT-261106-1830-00'; ram = $true }; baseline = @(); engagement = $null
    expected = @([pscustomobject]@{ id = 'LAPS-002'; seen = $true; on = @('DC-261101-00') }); checks = @(); notes = @()
    timeline = @(
        [pscustomobject]@{ at = '2026-11-06T18:40:00Z'; event = 'handed over'; detail = $null }
        [pscustomobject]@{ at = '2026-11-06T18:52:30Z'; event = 'cause identified'; detail = 'GPO gone' }
        [pscustomobject]@{ at = '2026-11-06T19:15:05Z'; event = 'repaired'; detail = 'check passed' }
    )
}
Save-CertRun -Config $config -Run $run
$s = Get-CertRunSummary -Run (Get-CertRun -Config $config -Id $run.id)
Assert 'a run from before 0.7 (InProgress, handed over) still loads; its summary has no timings' { $s.Repaired -and $s.CheckAttempts -eq 0 -and -not ($s.PSObject.Properties.Name -match 'Time|Handed') }
$rep = Get-Content (Write-CertReport -Config $config -Run $run) -Raw
Assert 'the report has no timer rows, but keeps every event with its timestamp' { $rep -notmatch 'Time to cause' -and $rep -notmatch 'Time to repair' -and $rep -match '\| Repair checks \| 0 \|' -and $rep -match '2026-11-06 18:52:30 \*\*cause identified\*\*: GPO gone' -and $rep -match '2026-11-06 18:40:00 \*\*handed over\*\*' }
Assert 'report has the module and timeline' { $rep -match 'gpo-deleted' -and $rep -match 'cause identified' -and $rep -match '\[x\] `LAPS-002`' }
Assert 'no solution in the report while the run is open' { $rep -notmatch 'Reference solution' }
$run.state = 'Reverted'
Assert 'solution included once reverted' { (Get-Content (Write-CertReport -Config $config -Run $run) -Raw) -match 'Reference solution' }

Write-Host 'Fixture runs'
$fixDir = Join-Path $tmp 'fixture-verify'
New-Item -ItemType Directory -Path $fixDir -Force | Out-Null
Set-Content (Join-Path $fixDir 'verify.ps1') @'
param($Context)
New-CertCheck -Name 'users' -Passed $true -Detail "total=$($Context.Options.total)" -Severity Medium
New-CertCheck -Name 'locked-out' -Passed ($Context.Options.total -ne 13) -Detail 'planned 5, actual 4' -Severity Medium
'@
$fm = [pscustomobject]@{ Manifest = [pscustomobject]@{ kind = 'fixture'; expected_failures = @(); verify = 'verify.ps1' }; Path = $fixDir }
$fixRun = [pscustomobject]@{ id = 'CERT-261127-2200-00'; state = 'Built'; blind = $false; targets = [pscustomobject]@{}; expected = @(); checks = @(); timeline = @(); updated_utc = $null; options = [pscustomobject]@{ total = 50 }
    module = [pscustomobject]@{ id = 'fix'; name = 'Fixture'; version = '1.0.0'; kind = 'fixture'; source = 'cert'; path = $fixDir }; lab = [pscustomobject]@{ site = 's'; release = 'r'; version = '1.6' }; set = @(); snapshot = [pscustomobject]@{ name = 'CERT-261127-2200-00' }; notes = @(); engagement = $null; assessor = $null; cert = '0.3.0'; owner = 't' }
Assert 'a fixture that reads back as planned passes, and the options reach verify' { (Test-CertBreak -Config $config -Lab $L -Run $fixRun -Module $fm 6>$null) -and $fixRun.timeline[-1].event -eq 'fixture checked' -and $fixRun.timeline[-1].detail -eq 'all 2 check(s) match' -and $fixRun.checks[-1].results[0].detail -eq 'total=50' }
$fixRun.options = [pscustomobject]@{ total = 13 }
Assert 'a mismatch is a warning, kept in the checks' { -not (Test-CertBreak -Config $config -Lab $L -Run $fixRun -Module $fm 6>$null 3>$null) -and $fixRun.timeline[-1].detail -like "1 of 2 check(s) don't match: locked-out" -and @($fixRun.checks).Count -eq 2 }
Assert-Throws 'a fixture has no repair to check' { Test-CertRepair -Config $config -Lab $L -Run $fixRun -Module $fm } '*is a fixture*no repair*'
Save-CertRun -Config $config -Run $fixRun
Set-Content (Join-Path (Get-CertRunsPath -Config $config) "$($fixRun.id)/password-pool.csv") 'x'
$frep = Get-Content (Write-CertReport -Config $config -Run $fixRun) -Raw
Assert 'fixture report: no time to repair; a Fixture section with the last read-back and the file' { $frep -notmatch 'Time to repair' -and $frep -match '## Fixture' -and $frep -match '\| locked-out \| warning \| planned 5, actual 4 \|' -and $frep -match 'password-pool\.csv' -and $frep -match '\| Options \| total=13 \|' -and $frep -notmatch 'Last repair check' }
Assert 'a scenario report is unchanged: no Fixture section' { (Get-Content (Write-CertReport -Config $config -Run $run) -Raw) -notmatch '## Fixture' }

Write-Host 'A repair with no handover and no timer (cert#6)'
$fixedDir = Join-Path $tmp 'scenario-verify'
New-Item -ItemType Directory -Path $fixedDir -Force | Out-Null
Set-Content (Join-Path $fixedDir 'verify.ps1') "param(`$Context)`nNew-CertCheck -Name 'gpo-back' -Passed `$true -Detail 'found'"
$sm = [pscustomobject]@{ Manifest = [pscustomobject]@{ id = 'scn'; kind = 'scenario'; expected_failures = @(); verify = 'verify.ps1' }; Path = $fixedDir }
$scnRun = [pscustomobject]@{ id = 'CERT-261130-1600-00'; state = 'Broken'; blind = $false; targets = [pscustomobject]@{}; expected = @(); checks = @(); updated_utc = $null; options = [pscustomobject]@{}
    module = [pscustomobject]@{ id = 'scn'; name = 'Scenario'; version = '1.0.0'; kind = 'scenario'; source = 'cert'; path = $fixedDir }; lab = [pscustomobject]@{ site = 's'; release = 'r'; version = '1.6' }; set = @(); snapshot = [pscustomobject]@{ name = 'CERT-261130-1600-00' }; notes = @(); engagement = $null; assessor = $null; cert = '0.7.0'; owner = 't'
    timeline = @([pscustomobject]@{ at = '2026-11-30T16:00:00Z'; event = 'broken'; detail = $null }) }
Add-CertRunNote -Config $config -Run $scnRun -CauseIdentified -Text 'GPO gone' 6>$null
$r = Test-CertRepair -Config $config -Lab $L -Run $scnRun -Module $sm 6>$null
Assert 'a run never handed over reaches Repaired; the event is just "check passed"' { $r.Passed -and $scnRun.state -eq 'Repaired' -and $scnRun.timeline[-1].event -eq 'repaired' -and $scnRun.timeline[-1].detail -eq 'check passed' }
Assert 'cause identified is kept, timestamped, before the repair' { $e = @($scnRun.timeline | Where-Object event -eq 'cause identified')[0]; $e -and $e.detail -eq 'GPO gone' -and [datetime]::Parse($e.at) -le [datetime]::Parse($scnRun.timeline[-1].at) }
$srep = Get-Content (Write-CertReport -Config $config -Run $scnRun) -Raw
Assert 'its report has no timer rows and one repair check' { $srep -notmatch 'Time to' -and $srep -match '\| Repair checks \| 1 \|' -and $srep -match 'cause identified' }

Write-Host 'Ending a run without a snapshot (fake guests and Proxmox)'
Assert 'a run record from before 0.6 (no revert) is rolled back' { (Get-CertRunRevert ([pscustomobject]@{ id = 'x' })) -eq 'snapshot' -and (Get-CertRunRevert ([pscustomobject]@{ revert = 'snapshot' })) -eq 'snapshot' -and (Get-CertRunRevert ([pscustomobject]@{ revert = 'cleanup' })) -eq 'cleanup' }
$cleanMod = Join-Path $tmp 'cleanmods/clean-fix'
New-Item -ItemType Directory -Path $cleanMod -Force | Out-Null
Set-Content (Join-Path $cleanMod 'module.yaml') "id: clean-fix`nversion: 1.0.0`nkind: fixture`ntargets:`n  - name: dc`n    select: pdc`ncleanup: cleanup.ps1`nsolution: solution.md`n"
Set-Content (Join-Path $cleanMod 'solution.md') '**What was built:** nothing real.'
Set-Content (Join-Path $cleanMod 'cleanup.ps1') @'
param($Context)
if ($Context.Options.fail) { throw 'the PDC said no' }
"deleted the pool on $($Context.Targets.dc.name)"
'@
& $cert {
    $script:GuestLog = [Collections.Generic.List[string]]::new()
    function script:Invoke-CertGuest {
        param($Lab, $Instance, [scriptblock] $ScriptBlock, [object[]] $ArgumentList = @(), [int] $TimeoutSeconds)
        $t = $ScriptBlock.ToString()
        $n = $Instance.name
        if ($t -match 'New-NetFirewallRule') { $script:GuestLog.Add("open:$n"); return [pscustomobject]@{ Done = 'winrm-https, winrm-http, rdp'; Rules = @('CERT-Assessor-WinRM-HTTPS', 'CERT-Assessor-RDP'); Listener = ($n -eq 'DC-261101-00'); RdpChanged = $true; DenyBefore = 1 } }
        if ($t -match 'objectSid') { $script:GuestLog.Add("delete:${n}:$($ArgumentList[0]):$($ArgumentList[1])"); return "$($ArgumentList[1]) deleted" }
        if ($t -match 'Remove-NetFirewallRule') { $script:GuestLog.Add("undo:${n}:$(@($ArgumentList[0]) -join '+'):$($ArgumentList[1]):$($ArgumentList[2]):$($ArgumentList[3])"); return 'undone' }
        if ($t -match 'quser') { $script:GuestLog.Add("mgmt:$n"); return 'nothing left on MGMT' }
        if ($t -match 'Get-ADReplicationPartnerMetadata') { $script:GuestLog.Add("sync:$n"); return [pscustomobject]@{ Ok = 3; Bad = @(); Left = @() } }
        throw "fake guest: unexpected script on $n"
    }
}
$dcs2 = @($L.Instances | Where-Object role -eq 'DC')
$accRun = [pscustomobject]@{ id = 'CERT-261130-0400-01'; assessor_access = @(); updated_utc = $null }
$accOut = Enable-CertAssessorAccess -Config $config -Lab $L -Run $accRun -Members $dcs2
Assert 'opening access records, per machine, what it changed' { $accOut -like 'DC-261101-00: winrm-https, winrm-http, rdp; DC-261101-01:*' -and @($accRun.assessor_access).Count -eq 2 -and (@($accRun.assessor_access[0].rules) -join ',') -eq 'CERT-Assessor-WinRM-HTTPS,CERT-Assessor-RDP' -and $accRun.assessor_access[0].listener -and -not $accRun.assessor_access[1].listener -and $accRun.assessor_access[0].rdp_changed -and $accRun.assessor_access[0].deny_ts_before -eq 1 }
Assert 'and saves it as it goes' { @((Get-CertRun -Config $config -Id 'CERT-261130-0400-01').assessor_access).Count -eq 2 }

function New-CleanupRun([string] $Id, [bool] $Fail) {
    [pscustomobject]@{
        id = $Id; cert = '0.6.0'; state = 'Built'; blind = $false; owner = 'tester'; created_utc = '2026-11-30T04:00:00Z'; updated_utc = $null
        module = [pscustomobject]@{ key = 'test/clean-fix'; id = 'clean-fix'; version = '1.0.0'; name = 'Clean fixture'; source = 'test'; path = $cleanMod; kind = 'fixture' }
        options = [pscustomobject]@{ fail = $Fail }
        lab = [pscustomobject]@{ site = 's'; release = 'r'; version = '1.6'; ledger_hash = 'changed-since' }
        set = @([pscustomobject]@{ name = 'DC-261101-00'; role = 'DC'; vmid = 100; node = 'pve01' })
        targets = [pscustomobject]@{ dc = @('DC-261101-00') }; assessor = $null
        revert = 'cleanup'; snapshot = $null; baseline = @()
        engagement = [pscustomobject]@{ access = 'domain-admin'; account = 'LAB\eng-2611300400' + $Id.Substring($Id.Length - 2); upn = 'x@y'; password = 'p'; sid = 'S-1-5-21-1-2-3-4001'; mgmt_rdp_granted = $false }
        assessor_access = @([pscustomobject]@{ name = 'DC-261101-01'; rules = @('CERT-Assessor-RDP', 'CERT-Assessor-ICMP'); listener = $true; rdp_changed = $true; deny_ts_before = 1 })
        expected = @(); checks = @(); timeline = @(); notes = @()
    }
}
$cr = New-CleanupRun 'CERT-261130-0400-02' $false
Save-CertRun -Config $config -Run $cr
& $cert { param($c, $r) Write-CertLock -Config $c -Run $r } $config $cr
& $cert { $script:PveCalls.Clear(); $script:GuestLog.Clear() }
$null = Restore-CertRun -Config $config -Lab $L -Run $cr 6>$null 3>$null
$ev = @($cr.timeline | ForEach-Object event)
$glog = @(& $cert { $script:GuestLog })
Assert 'ended: Reverted, a cleaned up event, the lock gone' { $cr.state -eq 'Reverted' -and $ev[-1] -eq 'cleaned up' -and -not (Test-Path $config.lock_path) }
Assert 'the ledger guard does not apply: nothing is rolled back' { $cr.lab.ledger_hash -ne $L.LedgerHash -and $cr.state -eq 'Reverted' }
Assert 'nothing rolled back, stopped or snapshotted on Proxmox' { -not @(& $cert { $script:PveCalls } | Where-Object { $_ -match 'rollback|/status/|/snapshot' }) }
Assert 'the module''s cleanup ran first, with the run''s targets' { $ev.IndexOf('module cleaned up') -eq 1 -and @($cr.timeline | Where-Object event -eq 'module cleaned up')[0].detail -eq 'deleted the pool on DC-261101-00' }
Assert 'then the engagement account, by its SID, on the PDC' { $glog[0] -eq 'delete:DC-261101-00:S-1-5-21-1-2-3-4001:eng-261130040002' -and $ev.IndexOf('account deleted') -gt $ev.IndexOf('module cleaned up') }
Assert 'then the assessor''s access, as recorded' { $glog[1] -eq 'undo:DC-261101-01:CERT-Assessor-RDP+CERT-Assessor-ICMP:True:True:1' -and $ev.IndexOf('assessor access undone') -gt $ev.IndexOf('account deleted') }
Assert 'then MGMT, the Notes and replication, as after a revert' { $glog -contains 'mgmt:MGMT-261102-00' -and $glog[-1] -eq 'sync:DC-261101-01' -and $ev -contains 'MGMT cleaned up' -and $ev -contains 'replication' }
Assert 'no SYSVOL repair or clock sync: nothing was rolled back' { $ev -notcontains 'SYSVOL' -and $ev -notcontains 'reverting' }
$crep = Get-Content (Write-CertReport -Config $config -Run $cr) -Raw
Assert 'the report says there was no snapshot' { $crep -match 'No snapshot: the run ends by deleting what it made' -and $crep -notmatch 'Snapshot set' }
Assert-Throws 'a run already ended is not ended twice' { Restore-CertRun -Config $config -Lab $L -Run $cr } '*already reverted*'

$cf = New-CleanupRun 'CERT-261130-0400-03' $true
Save-CertRun -Config $config -Run $cf
& $cert { param($c, $r) Write-CertLock -Config $c -Run $r } $config $cf
& $cert { $script:GuestLog.Clear() }
Assert-Throws 'a failed cleanup leaves the run open, and says so' { Restore-CertRun -Config $config -Lab $L -Run $cf 6>$null 3>$null } '*is still open: module cleanup failed*menu 9*'
$glog = @(& $cert { $script:GuestLog })
Assert 'the run is still open: not Reverted, the lock still there, the error in the timeline' { $cf.state -eq 'Built' -and (Get-CertActiveRun -Config $config).id -eq 'CERT-261130-0400-03' -and @($cf.timeline | Where-Object { $_.event -eq 'module cleanup failed' -and $_.detail -eq 'the PDC said no' }).Count -eq 1 }
Assert 'the domain admin account and the access are still removed' { ($glog -like 'delete:*').Count -eq 1 -and ($glog -like 'undo:*').Count -eq 1 -and $glog -notcontains 'mgmt:MGMT-261102-00' }
$cf.options = [pscustomobject]@{ fail = $false }
$null = Restore-CertRun -Config $config -Lab $L -Run $cf 6>$null 3>$null
Assert 'once the cause is fixed, ending it again works' { $cf.state -eq 'Reverted' -and -not (Test-Path $config.lock_path) }

& $cert { $script:GuestLog.Clear() }
$gone = [pscustomobject]@{ assessor_access = @([pscustomobject]@{ name = 'DC-260101-09'; rules = @('CERT-Assessor-RDP') }, [pscustomobject]@{ name = 'DC-261101-01'; rules = @('CERT-Assessor-ICMP'); listener = $false; rdp_changed = $false; deny_ts_before = $null }) }
Assert-Throws 'undoing access tries every machine, and names the one it could not' { Undo-CertAssessorAccess -Lab $L -Run $gone } "*DC-260101-09 isn't in the ledger any more (rules left: CERT-Assessor-RDP) (done: DC-261101-01: undone)*"
Assert 'a run record with nothing recorded has nothing to undo' { (Undo-CertAssessorAccess -Lab $L -Run ([pscustomobject]@{ id = 'old' })) -eq 'nothing recorded to undo' }

Write-Host 'Odds and ends'
$pw = 1..20 | ForEach-Object { New-CertPassword }
Assert 'passwords: 24 characters, every class' { @($pw | Where-Object { $_.Length -eq 24 -and $_ -cmatch '[A-Z]' -and $_ -cmatch '[a-z]' -and $_ -match '\d' -and $_ -match '[^A-Za-z0-9]' }).Count -eq 20 }
Assert 'passwords differ' { @($pw | Select-Object -Unique).Count -eq 20 }
Assert 'snapshot name rules' { (Test-CertSnapshotName 'CERT-261106-1830-00') -and -not (Test-CertSnapshotName '1abc') -and -not (Test-CertSnapshotName ('A' * 41)) }
Assert 'durations' { (Format-CertDuration ([timespan]::FromSeconds(42))) -eq '42s' -and (Format-CertDuration ([timespan]::FromMinutes(135))) -eq '2h 15m' }

Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
Write-Host "$script:passed passed, $script:failed failed"
if ($script:failed) { exit 1 }
