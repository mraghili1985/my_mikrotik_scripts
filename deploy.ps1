<#
.SYNOPSIS
  Installs the IKEv2 server on a MikroTik router over SSH.

.DESCRIPTION
  Fills the settings of ikev2-install.rsc, uploads it with scp,
  runs it with /import, then deletes the file from the router.
  Needs the Windows OpenSSH client (ssh, scp) and /ip service ssh on the router.
  You may be asked for the router password twice (scp, then ssh).

.EXAMPLE
  .\deploy.ps1 -Router 1.2.3.4 -Domain vpn1.example.com

.EXAMPLE
  .\deploy.ps1 -Router 1.2.3.4 -Domain vpn1.example.com -RadiusAddr 5.6.7.8 -RadiusSecret "s3cret" `
               -PoolNet 10.77.0.0/22 -PoolRange 10.77.0.10-10.77.3.250

.EXAMPLE
  .\deploy.ps1 -Router 1.2.3.4 -Uninstall
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $Router,
    [string] $Domain,
    [string] $User = 'admin',
    [int]    $Port = 22,
    [string] $KeyFile,
    [string] $PoolNet,
    [string] $PoolRange,
    [string] $Dns,
    [string] $RadiusAddr,
    [string] $RadiusSecret,
    [string] $Interim,
    [switch] $Force,
    [switch] $Uninstall
)

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path

foreach ($tool in 'ssh', 'scp') {
    if (-not (Get-Command $tool -ErrorAction SilentlyContinue)) {
        throw "$tool not found. Install the OpenSSH client: Add-WindowsCapability -Online -Name OpenSSH.Client~~~~0.0.1.0"
    }
}

function ConvertTo-RosString([string] $s) {
    '"' + ($s -replace '\\', '\\' -replace '"', '\"' -replace '\$', '\$') + '"'
}

function Set-RosSetting([string] $text, [string] $name, [string] $value) {
    $pattern = "(?m)^:local $name .*$"
    if ($text -notmatch $pattern) { throw "Setting '$name' not found in the script" }
    $line = ":local $name $value"
    [regex]::Replace($text, $pattern, { param($m) $line }.GetNewClosure())
}

if ($Uninstall) {
    $source = Join-Path $here 'ikev2-uninstall.rsc'
    $remote = 'ikev2-uninstall.rsc'
    $text = Get-Content -Raw -Encoding UTF8 $source
} else {
    if (-not $Domain) { throw '-Domain is required (the router''s public FQDN)' }
    if (($PoolNet -and -not $PoolRange) -or ($PoolRange -and -not $PoolNet)) {
        throw 'Give -PoolNet and -PoolRange together'
    }
    if ($PoolNet -and $PoolNet -notmatch '^\d{1,3}(\.\d{1,3}){3}/\d{1,2}$') { throw "Bad -PoolNet: $PoolNet" }
    if ($PoolRange -and $PoolRange -notmatch '^\d{1,3}(\.\d{1,3}){3}-\d{1,3}(\.\d{1,3}){3}$') { throw "Bad -PoolRange: $PoolRange" }
    if ($RadiusAddr -and -not $RadiusSecret) { throw '-RadiusSecret is required with -RadiusAddr' }

    $source = Join-Path $here 'ikev2-install.rsc'
    $remote = 'ikev2-install.rsc'
    $text = Get-Content -Raw -Encoding UTF8 $source
    $text = Set-RosSetting $text 'domain' (ConvertTo-RosString $Domain)
    if ($PoolNet)    { $text = Set-RosSetting $text 'poolNet' $PoolNet
                       $text = Set-RosSetting $text 'poolRange' (ConvertTo-RosString $PoolRange) }
    if ($Dns)        { $text = Set-RosSetting $text 'dnsServers' (ConvertTo-RosString $Dns) }
    if ($RadiusAddr) { $text = Set-RosSetting $text 'radiusAddr' (ConvertTo-RosString $RadiusAddr)
                       $text = Set-RosSetting $text 'radiusSecret' (ConvertTo-RosString $RadiusSecret) }
    if ($Interim)    { if ($Interim -notmatch '^\d+[smh]?$') { throw "Bad -Interim: $Interim (e.g. 20s, 1m)" }
                       $text = Set-RosSetting $text 'radiusInterim' (ConvertTo-RosString $Interim) }
    if ($Force)      { $text = Set-RosSetting $text 'force' 'true' }
}

# RouterOS wants plain UTF-8 without BOM and LF line ends.
$tmp = Join-Path ([IO.Path]::GetTempPath()) ("ikev2-" + [guid]::NewGuid().ToString('N') + '.rsc')
[IO.File]::WriteAllText($tmp, ($text -replace "`r`n", "`n"), (New-Object Text.UTF8Encoding $false))

$sshArgs = @('-o', 'StrictHostKeyChecking=accept-new')
if ($KeyFile) { $sshArgs += @('-i', $KeyFile) }
$target = "$User@$Router"

try {
    Write-Host "Uploading $remote to $Router ..." -ForegroundColor Cyan
    & scp @sshArgs -P $Port $tmp "${target}:$remote"
    if ($LASTEXITCODE -ne 0) { throw "scp failed ($LASTEXITCODE)" }

    Write-Host "Running $remote (the certificate step can take up to 3 minutes) ..." -ForegroundColor Cyan
    # No double quotes inside: Windows PowerShell 5.1 strips them when calling ssh.
    # :onerror so the file is removed from the router even when the script stops.
    & ssh @sshArgs -p $Port $target ":onerror e in={ /import file-name=$remote verbose=no } do={ :put (`"STOPPED: `" . `$e) }; /file remove $remote"
    if ($LASTEXITCODE -ne 0) { throw "ssh failed ($LASTEXITCODE)" }
}
finally {
    Remove-Item $tmp -ErrorAction SilentlyContinue
}
