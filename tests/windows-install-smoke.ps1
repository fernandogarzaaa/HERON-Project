# Runs scripts/install.ps1 on a Linux or Mac computer that has PowerShell, with stand-ins for the download and for
# Windows' own parts. Nothing is downloaded and nothing outside a temporary folder changes.
# In a block of its own, so that PowerShell's own modules do not see the stand-ins.
& {
$ErrorActionPreference = "Stop"
$tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("heron-test-" + [System.Guid]::NewGuid().ToString("N"))
$release = Join-Path $tmp "release"
$env:LOCALAPPDATA = Join-Path $tmp "local"
$env:HERON_DOWNLOAD_BASE = $release
$programs = Join-Path $env:LOCALAPPDATA "Programs"
$dest = Join-Path $programs "Heron"
New-Item -ItemType Directory -Force $release, $programs | Out-Null
$installer = Join-Path $tmp "install.ps1"
$startMenu = '[Environment]::GetFolderPath("Programs")'
$source = Get-Content -Raw (Join-Path $PSScriptRoot "../scripts/install.ps1")
if (-not $source.Contains($startMenu)) { throw "The Start menu folder has no stand-in." }
Set-Content $installer $source.Replace($startMenu, '$env:LOCALAPPDATA')

$state = @{ renames = 0; failRename = 0; problem = "" }
function Invoke-WebRequest { param([switch]$UseBasicParsing, $Uri, $OutFile) Copy-Item $Uri $OutFile }
function New-Object { param($ComObject)
    $shortcut = [pscustomobject]@{ TargetPath = ""; WorkingDirectory = ""; Description = "" } | Add-Member -PassThru ScriptMethod Save { }
    [pscustomobject]@{ made = $shortcut } | Add-Member -PassThru ScriptMethod CreateShortcut { $this.made }
}
# The programs in the package are shell scripts here.
function Expand-Archive { param($Path, $DestinationPath, [switch]$Force)
    Microsoft.PowerShell.Archive\Expand-Archive @PSBoundParameters
    chmod -R u+rwx $DestinationPath
}
function Rename-Item { param($LiteralPath, $NewName)
    $state.renames++
    if ($state.renames -eq $state.failRename) { throw "The folder is in use." }
    Microsoft.PowerShell.Management\Rename-Item -LiteralPath $LiteralPath -NewName $NewName
}

function Publish([string]$version, [string[]]$files, [int]$exit = 0) {
    $folder = Join-Path $tmp "build"
    Remove-Item -Recurse -Force $folder -ErrorAction SilentlyContinue
    New-Item -ItemType Directory $folder | Out-Null
    foreach ($file in $files) { Set-Content (Join-Path $folder $file) "#!/bin/sh`n# $version`nexit $exit" }
    $zip = Join-Path $release "Heron-windows-x64.zip"
    Compress-Archive -Force -Path (Join-Path $folder "*") -DestinationPath $zip
    Set-Content (Join-Path $release "SHA256SUMS.txt") "$((Get-FileHash -Algorithm SHA256 $zip).Hash.ToLower())  Heron-windows-x64.zip"
}
function Install { $state.renames = 0; try { & $installer 6>$null; $true } catch { $state.problem = "$_"; $false } }
function Installed { "$(@(Get-Content (Join-Path $dest "heron-cli.exe") -ErrorAction SilentlyContinue)[1])".TrimStart("# ") }
function Check($holds, $what) { if (-not $holds) { throw "FAIL: $what ($($state.problem))" } }
function OnlyHeron { @(Get-ChildItem -Force $programs).Name -join "," }

try {
    $both = "Heron.exe", "heron-cli.exe"
    Publish "one" ($both + "gone-later.txt")
    Check (Install) "a first install"
    Check ((Installed) -eq "one") "the first version is there"
    Set-Content (Join-Path $dest "unins000.exe") "uninstaller"
    Set-Content (Join-Path $dest "unins000.dat") "its record"

    # Each of these must fail and keep the version that was there.
    Publish "two" @("Heron.exe")
    Check (-not (Install)) "a package without the command-line tool is refused"
    Check ((Installed) -eq "one") "a package without the command-line tool lost the old version"
    Publish "two" $both 1
    Check (-not (Install)) "a version that does not start is refused"
    Check ((Installed) -eq "one") "a version that does not start replaced the old one"
    Publish "two" $both
    foreach ($step in 1, 2) {
        $state.failRename = $step
        Check (-not (Install)) "a folder in use stops the install (rename $step)"
        Check ((Installed) -eq "one") "a folder in use lost the old version (rename $step)"
        Check (Test-Path (Join-Path $dest "unins000.dat")) "the uninstaller is gone (rename $step)"
        Check ((OnlyHeron) -eq "Heron") "left behind: $(OnlyHeron)"
    }
    $state.failRename = 0

    # Stopped between the two renames: the next try starts from the old version.
    Rename-Item $dest "Heron.old"
    Publish "two" $both 1
    Check (-not (Install)) "a version that does not start is refused after a stop"
    Check ((Installed) -eq "one") "the version that was moved away did not come back"
    Publish "two" $both

    Check (Install) "an update"
    Check ((Installed) -eq "two") "the update is there"
    Check (-not (Test-Path (Join-Path $dest "gone-later.txt"))) "a file of the old version is still there"
    Check ((Get-Content (Join-Path $dest "unins000.dat")) -eq "its record") "the uninstaller is gone"
    Check ((OnlyHeron) -eq "Heron") "left behind: $(OnlyHeron)"
    Write-Host "Windows installer test: OK"
} finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
}
}
