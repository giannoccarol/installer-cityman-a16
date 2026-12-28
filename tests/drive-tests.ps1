# Which drive the full install accepts as EFIESP. Takes the two functions out of
# installer.ps1 and gives them a fake Get-Volume: no phone and no Windows needed.
#
#   pwsh -NoProfile -File tests/drive-tests.ps1
$ErrorActionPreference = 'Stop'
$file = Join-Path (Split-Path -Parent $PSScriptRoot) 'installer.ps1'
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$errors)
if ($errors) { $errors | ForEach-Object { Write-Host "FAIL parse: $_" }; exit 1 }
foreach ($name in 'Get-DriveLabel', 'Install-Efiesp', 'Stop-Install') {
    $f = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $name }, $true)
    . ([scriptblock]::Create($f.Extent.Text))
}

$script:Said = @()
$script:Labels = @{ E = 'EFIESP'; F = 'MainOS'; G = 'Data'; H = '' }
function Get-Volume { param($DriveLetter, $ErrorAction)
    if (-not $script:Labels.ContainsKey([string]$DriveLetter)) { throw 'no such volume' }
    return [pscustomobject]@{ FileSystemLabel = $script:Labels[[string]$DriveLetter] }
}
function Write-Step([string]$Text) { }
function Write-Info([string]$Text) { }
function Write-Warn([string]$Text) { $script:Said += "WARNING: $Text" }
function Wait-Enter([string]$Text) { }
function Select-EfiEsp { return $script:Chosen }
function Get-FullPath([string]$Path) { return $Path }
function Join-Parts([string[]]$Parts) { return ($Parts -join '/') }
function Test-Path { return $true }
function Get-ResumeCommand([string]$Step) { return $Step }
# the questions come after the check of the drive: getting here means it was accepted
function Confirm-Word([string]$Text, [string]$Word, [string]$StopText) { throw "ASKED: $Word" }

$bad = 0
function Check([string]$What, [bool]$Good) {
    if ($Good) { Write-Host "  ok   $What" } else { Write-Host "  FAIL $What"; $script:bad++ }
}
function Outcome([string]$Path) {
    $script:Chosen = $Path; $script:Said = @()
    try { Install-Efiesp } catch { return $_.Exception.Message }
    return 'went on without asking'
}

Check 'EFIESP drive: accepted, no warning' ((Outcome 'E:\') -like 'ASKED:*' -and $script:Said -notmatch 'drive label')
Check 'MainOS drive: stops before any question' ((Outcome 'F:\') -like "INSTALLER: F:\ is the phone's MainOS drive*")
Check 'MainOS drive without the backslash: stops too' ((Outcome 'F:') -like 'INSTALLER: *MainOS*')
Check 'EFIESP folder inside MainOS: accepted' ((Outcome 'F:\EFIESP') -like 'ASKED:*' -and $script:Said -notmatch 'drive label')
Check 'another drive: a warning, then the question' ((Outcome 'G:\') -like 'ASKED:*' -and ($script:Said -match "'Data', not EFIESP"))
Check 'drive without a label: accepted' ((Outcome 'H:\') -like 'ASKED:*' -and $script:Said -notmatch 'drive label')
Check 'drive Windows says nothing about: accepted' ((Outcome 'Z:\') -like 'ASKED:*' -and $script:Said -notmatch 'drive label')
exit $bad
