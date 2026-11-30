<#
.SYNOPSIS
    password-pool: deletes the pool at the end of a run that took no snapshot.
.DESCRIPTION
    Runs on the PDC emulator, in one call. Deletes only objects whose
    adminDescription starts with "CERT password-pool" (break.ps1 flags
    everything it creates), in this order:
      1. flagged users in the pool OU
      2. flagged PSOs whose names start with the pool prefix
      3. flagged groups in the pool OU
      4. the pool OU, if it's flagged (this module made it) and now empty
    Anything unflagged is left alone, and so is an OU that still holds
    something. It doesn't match the run id, so it also clears what an
    interrupted earlier run left behind. Nothing is deleted recursively. Safe
    to run again: a second run finds nothing and deletes nothing.

    CERT calls it only for a run without a snapshot (a revert removes the
    pool anyway). Returns one line of counts for the timeline.
#>
param([Parameter(Mandatory)] $Context)

. (Join-Path $Context.ModulePath 'pool.ps1')

$ouDn = Get-PoolOUPath -Inventory $Context.Lab.Inventory

$r = Invoke-CertTarget -Context $Context -Instance $Context.Targets.dc -ArgumentList $ouDn, $PoolPsoPrefix, $PoolFlagPrefix -ScriptBlock {
    param($OuDn, $PsoPrefix, $FlagPrefix)
    $ErrorActionPreference = 'Stop'
    Import-Module ActiveDirectory
    $pdc = (Get-ADDomain).PDCEmulator
    $filter = "(adminDescription=$FlagPrefix*)"
    $users = 0; $psos = 0; $groups = 0; $ou = 'not there'
    $ouObj = $null
    try { $ouObj = Get-ADOrganizationalUnit -Identity $OuDn -Properties adminDescription -Server $pdc } catch { }

    if ($ouObj) {
        # 1. Users (the PSOs and groups they're in can then go cleanly).
        foreach ($u in @(Get-ADUser -SearchBase $OuDn -SearchScope OneLevel -LDAPFilter $filter -Server $pdc)) {
            Remove-ADUser -Identity $u -Server $pdc -Confirm:$false
            $users++
        }
    }

    # 2. PSOs: in the Password Settings Container, named with the pool prefix, and flagged.
    foreach ($p in @(Get-ADFineGrainedPasswordPolicy -Filter "Name -like '$PsoPrefix-*'" -Properties adminDescription -Server $pdc)) {
        if ([string] $p.adminDescription -notlike "$FlagPrefix*") { continue }
        Remove-ADFineGrainedPasswordPolicy -Identity $p -Server $pdc -Confirm:$false
        $psos++
    }

    if ($ouObj) {
        # 3. Groups.
        foreach ($g in @(Get-ADGroup -SearchBase $OuDn -SearchScope OneLevel -LDAPFilter $filter -Server $pdc)) {
            Remove-ADGroup -Identity $g -Server $pdc -Confirm:$false
            $groups++
        }

        # 4. The OU: only if this module made it, and only when nothing is left in it.
        $left = @(Get-ADObject -SearchBase $OuDn -SearchScope OneLevel -Filter * -Server $pdc).Count
        if ([string] $ouObj.adminDescription -notlike "$FlagPrefix*") { $ou = 'kept (it was there before the pool, not flagged)' }
        elseif ($left) { $ou = "kept ($left object(s) in it that the pool didn't make)" }
        else { Remove-ADOrganizationalUnit -Identity $OuDn -Server $pdc -Confirm:$false; $ou = 'deleted' }
    }

    [pscustomobject]@{ Users = $users; Psos = $psos; Groups = $groups; Ou = $ou; Pdc = $pdc }
}

$r = @($r | Where-Object { $_ -and $_.PSObject.Properties['Users'] })[-1]
if (-not $r) { throw 'The PDC returned no result for the cleanup.' }
"pool deleted on $($r.Pdc): $($r.Users) user(s), $($r.Psos) PSO(s), $($r.Groups) group(s); pool OU $ouDn $($r.Ou)"
