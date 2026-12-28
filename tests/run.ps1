# Runs a wizard from start to finish against stand-ins for rclone and MEGAcmd.
# No MEGA account, network or existing rclone config is used.
#   pwsh tests/run.ps1 -Target fish         on Linux
#   powershell -File tests\run.ps1          on Windows, also works with pwsh
param(
    [ValidateSet('windows', 'fish')][string]$Target = 'windows',
    [string]$ScriptDir = (Split-Path -Parent $PSScriptRoot),
    [string]$Rclone = '',
    [string]$WorkDir = '',
    # Also tests the installer in the real Start menu and a zip of more than 4 GB.
    [switch]$Full
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
$onWindows = $env:OS -eq 'Windows_NT'
$utf8 = New-Object Text.UTF8Encoding($false)
$standIns = Join-Path $PSScriptRoot 'stand-in'
if (-not $Rclone) { $Rclone = @(Get-Command 'rclone' -CommandType Application)[0].Path }
$Rclone = (Resolve-Path -LiteralPath $Rclone).ProviderPath
$ScriptDir = (Resolve-Path -LiteralPath $ScriptDir).ProviderPath
if (-not $WorkDir) { $WorkDir = Join-Path ([IO.Path]::GetTempPath()) "mega-wizard-tests-$PID" }

$accent = [string][char]0xE9
$kanji = [string][char]0x65E5 + [char]0x672C
$email = 'me@example.com'
$password = '-p "q" \ %PATH% & ^' + $accent + ' $x''\'
$script:Failed = 0
$script:Passed = 0
$script:Case = ''

function Assert($Condition, [string]$What) {
    if ($Condition) {
        $script:Passed++
    } else {
        $script:Failed++
        Write-Host "FAIL [$script:Case] $What" -ForegroundColor Red
        if ($script:Last) { Write-Host $script:Last.Output }
        $script:Last = $null
    }
}

function Assert-Equal($Actual, $Expected, [string]$What) {
    Assert ("$Actual" -ceq "$Expected") "$What (expected '$Expected', got '$Actual')"
}

function Install-StandIns([string]$Bin, [string]$MegaDir) {
    if ($onWindows) {
        $compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
        $built = Join-Path $Bin 'rclone.exe'
        & $compiler /nologo "/out:$built" /r:System.Core.dll (Join-Path $standIns 'StandIn.cs') | Out-Host
        if ($LASTEXITCODE -ne 0) { throw 'The stand-in did not compile.' }
        Copy-Item -LiteralPath $built -Destination (Join-Path $MegaDir 'MEGAclient.exe')
        return
    }
    $names = @{ 'rclone.sh' = @('rclone.exe'); 'megacmd.sh' = @() }
    if ($Target -eq 'fish') {
        $names = @{ 'rclone.sh' = @('rclone'); 'megacmd.sh' = @() }
        # Only these programs can be found, so an installed MEGAcmd or file picker is never started.
        foreach ($tool in 'env bash fish awk sort mktemp stat du find realpath dirname basename date tail tr wc cat cp mv ls mkdir rm rmdir seq numfmt zip timeout tee sleep grep head'.Split(' ')) {
            $path = @(Get-Command $tool -CommandType Application)[0].Path
            [void](New-Item -ItemType SymbolicLink -Path (Join-Path $Bin $tool) -Target $path)
        }
        [IO.File]::WriteAllText((Join-Path $Bin 'wl-copy'), "#!/usr/bin/env bash`ncat >`"`$STANDIN_ROOT/clipboard`"`n")
        [IO.File]::WriteAllText((Join-Path $Bin 'xdg-open'), "#!/usr/bin/env bash`nprintf '%s' `"`$1`" >`"`$STANDIN_ROOT/opened`"`n")
        foreach ($command in 'whoami', 'login', 'logout', 'export', 'put') {
            Copy-Item (Join-Path $standIns 'megacmd.sh') (Join-Path $MegaDir "mega-$command")
        }
    } else {
        Copy-Item (Join-Path $standIns 'megacmd.sh') (Join-Path $MegaDir 'MEGAclient.exe')
    }
    foreach ($name in $names['rclone.sh']) { Copy-Item (Join-Path $standIns 'rclone.sh') (Join-Path $Bin $name) }
    & chmod -R +x $Bin $MegaDir
}

if (Test-Path -LiteralPath $WorkDir) { throw "$WorkDir already exists." }
$bin = Join-Path $WorkDir 'bin'
$megaDir = Join-Path $WorkDir 'megacmd'
[void](New-Item -ItemType Directory -Force -Path $bin, $megaDir)
Install-StandIns $bin $megaDir

# Gives each case its own home, config, drive and source files.
function New-Case([string]$Name) {
    $script:Case = $Name
    $script:Last = $null
    $script:Home_ = Join-Path $WorkDir ($Name -replace '[^a-z0-9]', '-')
    $script:Root = Join-Path $script:Home_ 'drives'
    $script:Drive = Join-Path $script:Root 'Mega'
    $script:Config = Join-Path $script:Home_ 'rclone.conf'
    $script:Files = Join-Path $script:Home_ 'my [files]'
    $script:LocalData = Join-Path $script:Home_ 'Local App [data]'
    foreach ($folder in $script:Drive, (Join-Path $script:Root 'bin-Mega'), $script:Files, $script:LocalData) {
        [void][IO.Directory]::CreateDirectory($folder)
    }
    [IO.File]::WriteAllText($script:Config, '')
    if ($onWindows) { Set-Clipboard -Value 'untouched' }
    Write-Host "  $Name"
}

function Add-File([string]$Base, [string]$Rel, [string]$Text) {
    $file = [IO.Path]::Combine($Base, $Rel.Replace('/', [string][IO.Path]::DirectorySeparatorChar))
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file))
    [IO.File]::WriteAllText($file, $Text, $utf8)
    return $file
}

function Add-SavedAccount([string]$Obscured = '') {
    if (-not $Obscured) { $Obscured = Get-Obscured $password }
    [IO.File]::WriteAllText($script:Config, "[Mega]`ntype = mega`nuser = $email`npass = $Obscured`n", $utf8)
}

# Go programs undo the usual Windows quoting, so the wizard's own function would hide a mistake here.
function Get-Obscured([string]$Text) {
    $info = New-Object Diagnostics.ProcessStartInfo($Rclone, 'obscure -')
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $process = [Diagnostics.Process]::Start($info)
    $bytes = $utf8.GetBytes($Text)
    $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $process.StandardInput.Close()
    $value = $process.StandardOutput.ReadToEnd().Trim()
    $process.WaitForExit()
    return $value
}

function Invoke-Wizard([string[]]$Answers, [string]$Path = '', [switch]$MegaCmd, [long]$Total = 21474836480) {
    $info = New-Object Diagnostics.ProcessStartInfo
    $arguments = @()
    if ($Target -eq 'fish') {
        $info.FileName = (Join-Path $bin 'fish')
        $arguments += (Join-Path $ScriptDir 'mega-upload-wizard.fish')
        $info.EnvironmentVariables.Clear()
        $search = $bin
        if ($MegaCmd) { $search = "${megaDir}:$bin" }
        $info.EnvironmentVariables['PATH'] = $search
        $info.EnvironmentVariables['WAYLAND_DISPLAY'] = 'stand-in'
        $info.EnvironmentVariables['LANG'] = 'C.UTF-8'
    } else {
        $info.FileName = (Get-Process -Id $PID).Path
        $arguments += '-NoProfile'
        if ($onWindows) { $arguments += @('-ExecutionPolicy', 'Bypass') }
        $arguments += @('-File', (Join-Path $ScriptDir 'mega-upload-wizard.ps1'))
        $info.EnvironmentVariables['PATH'] = $bin + [IO.Path]::PathSeparator + $env:PATH
        $info.EnvironmentVariables['LOCALAPPDATA'] = $script:LocalData
        $info.EnvironmentVariables['USERPROFILE'] = $script:Home_
        $installed = Join-Path $script:LocalData 'MEGAcmd'
        if ($MegaCmd -and -not (Test-Path -LiteralPath $installed)) { Copy-Item -LiteralPath $megaDir -Destination $installed -Recurse }
    }
    if ($Path) { $arguments += $Path }
    # None of these paths contain a quote or end in a backslash.
    $info.Arguments = ($arguments | ForEach-Object { '"' + $_ + '"' }) -join ' '
    $info.EnvironmentVariables['HOME'] = $script:Home_
    $info.EnvironmentVariables['RCLONE_CONFIG'] = $script:Config
    $info.EnvironmentVariables['STANDIN_RCLONE'] = $Rclone
    $info.EnvironmentVariables['STANDIN_ROOT'] = $script:Root
    $info.EnvironmentVariables['STANDIN_PASSWORD'] = $password
    $info.EnvironmentVariables['STANDIN_TOTAL'] = "$Total"
    $info.WorkingDirectory = $script:Files
    $info.UseShellExecute = $false
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = $utf8
    $info.StandardErrorEncoding = $utf8
    $process = [Diagnostics.Process]::Start($info)
    $output = $process.StandardOutput.ReadToEndAsync()
    $errors = $process.StandardError.ReadToEndAsync()
    $bytes = $utf8.GetBytes(($Answers -join "`n") + "`n")
    $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $process.StandardInput.Close()
    if (-not $process.WaitForExit(180000)) {
        $process.Kill()
        throw "The wizard did not finish in case '$script:Case'."
    }
    $script:Last = [pscustomobject]@{ Code = $process.ExitCode; Output = $output.Result + $errors.Result }
    return $script:Last
}

function Get-DriveFiles([string]$Folder = $script:Drive) {
    $files = @([IO.Directory]::GetFiles($Folder, '*', [IO.SearchOption]::AllDirectories))
    $names = @($files | ForEach-Object { $_.Substring($Folder.Length + 1).Replace('\', '/') })
    [Array]::Sort($names, [StringComparer]::Ordinal)
    return ($names -join '|')
}

function Get-Copied {
    if ($onWindows) { return ((Get-Clipboard -Raw) -replace "`r`n", "`n").TrimEnd("`n") }
    if ($Target -ne 'fish') { return $null }
    return [IO.File]::ReadAllText((Join-Path $script:Root 'clipboard'))
}

function Assert-Copied([string]$Expected) {
    $copied = Get-Copied
    if ($null -ne $copied) { Assert-Equal $copied $Expected 'clipboard' }
}

function Get-LinkFile {
    $folder = Join-Path $script:Home_ '.local/share/mega-upload-wizard/links'
    if ($Target -ne 'fish') { $folder = Join-Path (Join-Path $script:LocalData 'mega-upload-wizard') 'links' }
    $files = @([IO.Directory]::GetFiles($folder))
    return [IO.File]::ReadAllText($files[0])
}

Write-Host "Target: $Target, PowerShell $($PSVersionTable.PSVersion)"

New-Case 'add an account and upload a file'
$name = "we [ird] & 100% ($accent$kanji) 'q' ^x.txt"
$file = Add-File $script:Files $name 'hello'
$run = Invoke-Wizard @('a', $email, $password, 'n', "Fotos $accent//2024/", 'y', '', 'y', 'n') $file
Assert-Equal $run.Code 0 'exit code'
Assert ($run.Output.Contains("Added and logged in to Mega as $email.")) 'account was added'
Assert ($run.Output.Contains("File on MEGA: Mega:Fotos $accent/2024/$name")) 'shows the target'
Assert-Equal (Get-DriveFiles) "Fotos $accent/2024/$name" 'uploaded files'
Assert-Copied 'https://mega.nz/file/weird100qxtxt#key'

New-Case 'long password that looks obscured already'
$normal = $password
$password = 'AbCdEfGhIjKlMnOpQrStUvWx'
$file = Add-File $script:Files 'a.txt' 'a'
$run = Invoke-Wizard @('a', $email, $password, 'n', '', '', 'n') $file
Assert-Equal $run.Code 0 'exit code'
Assert ($run.Output.Contains('Cancelled. Nothing was uploaded.')) 'cancelled at the summary'
Assert-Equal (Get-DriveFiles) '' 'nothing uploaded'
$password = $normal

New-Case 'wrong password'
$run = Invoke-Wizard @('a', $email, 'wrong')
Assert-Equal $run.Code 1 'exit code'
Assert ($run.Output.Contains("Could not log in to $email.")) 'says the login failed'
Assert ($run.Output.Contains('No input received.')) 'stops at the end of the input'
Assert (-not [IO.File]::ReadAllText($script:Config).Contains('[Mega]')) 'the account was not kept'

New-Case 'saved password that starts with a dash'
do { $obscured = Get-Obscured $password } until ($obscured.StartsWith('-'))
Add-SavedAccount $obscured
$file = Add-File $script:Files 'a.txt' 'a'
$run = Invoke-Wizard @('1', 'n', '', '', 'n') $file
Assert-Equal $run.Code 0 'exit code'
Assert (-not $run.Output.Contains('(logged out)')) 'still counts as logged in'

New-Case 'log out and in again'
Add-SavedAccount
$file = Add-File $script:Files 'a.txt' 'a'
$run = Invoke-Wizard @('l', '1', 'y', '1', $password, 'n', '', '', 'n') $file
Assert-Equal $run.Code 0 'exit code'
Assert ($run.Output.Contains('Mega (logged out)')) 'shows the account as logged out'
Assert ($run.Output.Contains('Logged in to Mega.')) 'logged in again'
$backups = @([IO.Directory]::GetFiles($script:Home_, 'rclone.conf.bak-*'))
Assert-Equal $backups.Count 1 'config backups'

New-Case 'zip a folder typed by hand'
Add-SavedAccount
$folder = Join-Path $script:Files "My $kanji [set]"
[void](Add-File $folder 'one.txt' 'one')
[void](Add-File $folder "sub [1]/t$accent.txt" 'two')
[void][IO.Directory]::CreateDirectory((Join-Path $folder 'empty'))
$run = Invoke-Wizard @('', '', 'd', $folder.Replace(' ', $(if ($Target -eq 'fish') { '\ ' } else { ' ' })), '', '', '', 'y', 'n')
Assert-Equal $run.Code 0 'exit code'
Assert ($run.Output.Contains('2 files')) 'counts the files'
Assert-Equal (Get-DriveFiles) "My $kanji [set].zip" 'uploaded files'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $script:Drive "My $kanji [set].zip"))
$entries = @($zip.Entries | ForEach-Object { $_.FullName })
$zip.Dispose()
[Array]::Sort($entries, [StringComparer]::Ordinal)
$top = "My $kanji [set]/"
Assert-Equal ($entries -join '|') "$top|${top}empty/|${top}one.txt|${top}sub [1]/|${top}sub [1]/t$accent.txt" 'zip contents'
$cache = Join-Path $script:Home_ '.cache/mega-upload-wizard'
if ($Target -ne 'fish') { $cache = Join-Path (Join-Path $script:LocalData 'mega-upload-wizard') 'cache' }
Assert-Equal @([IO.Directory]::GetFileSystemEntries($cache)).Count 0 'left in the cache'

New-Case 'folder as separate files'
Add-SavedAccount
$folder = Join-Path $script:Files 'set'
[void](Add-File $folder 'b [2].txt' 'b')
[void](Add-File $folder 'sub/a.txt' 'a')
$run = Invoke-Wizard @('1', 'n', '2', '', '', 'y', 'n') $folder
Assert-Equal $run.Code 0 'exit code'
Assert-Equal (Get-DriveFiles) 'set/b [2].txt|set/sub/a.txt' 'uploaded files'
Assert ((Get-LinkFile).Contains("b [2].txt`thttps://mega.nz/file/b2txt#key")) 'link file'
Assert ((Get-Copied) -notmatch 'untouched') 'clipboard was set'

New-Case 'a link that cannot be created'
Add-SavedAccount
$folder = Join-Path $script:Files 'set'
[void](Add-File $folder 'nolink.txt' 'b')
$run = Invoke-Wizard @('1', 'n', '2', '', '', 'y') $folder
Assert-Equal $run.Code 1 'exit code'
Assert ($run.Output.Contains('1 of 1 links could not be created.')) 'counts the failed links'
Assert ((Get-LinkFile).Contains("nolink.txt`tFAILED")) 'link file'

New-Case 'folder link through MEGAcmd'
Add-SavedAccount
$folder = Join-Path $script:Files 'set one'
[void](Add-File $folder 'a.txt' 'a')
$run = Invoke-Wizard @('1', 'n', '3', 'In', 'y', '', 'y', 'n') $folder -MegaCmd
Assert-Equal $run.Code 0 'exit code'
Assert ($run.Output.Contains('Folder on MEGA: Mega:In/set one')) 'shows the folder link'
Assert-Copied 'https://mega.nz/folder/AbC_1-2#kEy_3-4'
[void](Add-File $folder 'sub/new.txt' 'new')
$run = Invoke-Wizard @('1', 'n', '3', 'In', '', 'y', 'y', 'n') $folder -MegaCmd
Assert-Equal $run.Code 0 'exit code of the merge'
Assert ($run.Output.Contains('already shared, so its existing link is used')) 'reuses the link'
Assert-Equal (Get-DriveFiles) 'In/set one/a.txt|In/set one/sub/new.txt' 'merged files'

New-Case 'folder link without MEGAcmd'
Add-SavedAccount
$folder = Join-Path $script:Files 'set'
[void](Add-File $folder 'a.txt' 'a')
$open = 'n'
if ($Target -eq 'fish') { $open = 'y' }
$run = Invoke-Wizard @('1', 'n', '3', '', '', 'y', $open) $folder
Assert-Equal $run.Code 0 'exit code'
Assert ($run.Output.Contains('MEGAcmd is not installed')) 'says MEGAcmd is missing'
if ($Target -eq 'fish') {
    # fish leaves its prompts out when the answers are piped in, so check the opened address.
    Assert-Equal ([IO.File]::ReadAllText((Join-Path $script:Root 'opened'))) 'https://mega.nz/fm/idset' 'opened address'
} else {
    Assert ($run.Output.Contains('Open the uploaded folder in MEGA web?')) 'found the folder id'
}

New-Case 'browse and delete'
Add-SavedAccount
[void](Add-File $script:Drive 'big/one.bin' ('x' * 5000))
[void](Add-File $script:Drive 'big/two.bin' ('x' * 3000))
[void](Add-File $script:Drive 'c.txt' ('x' * 2000))
[void](Add-File $script:Drive "d [$accent] 'x' & 50%.txt" ('x' * 1025))
[void](Add-File $script:Drive 'e.txt' ('x' * 500))
[void](Add-File $script:Drive 'f/locked.txt' ('x' * 10))
$run = Invoke-Wizard @('v', '1', 'd 9', '1', 'd 2', '2', 'y', 'u', 'd3 4', '1', 'd 1-1', '2', 'n', '3', 'd1', '2', 'y', 'u', 'e', 'y', 'q')
Assert-Equal $run.Code 0 'exit code'
Assert ($run.Output.Contains('big/  (2 files)')) 'lists folders with their file count'
Assert ($run.Output -match '1\.\s+7\.9KiB\s') 'adds up the folder size'
Assert ($run.Output -match '3\.\s+1\.1KiB\s') 'rounds sizes up'
Assert ($run.Output.Contains('Use numbers from the list')) 'refuses a number outside the list'
Assert ($run.Output.Contains('Moved to the rubbish bin.')) 'moves to the rubbish bin'
Assert ($run.Output.Contains('1 of 1 could not be deleted.')) 'reports a failed delete'
Assert ($run.Output.Contains('Rubbish bin emptied.')) 'empties the rubbish bin'
Assert-Equal (Get-DriveFiles) 'big/one.bin|c.txt|f/locked.txt' 'what is left'
Assert-Equal (Get-DriveFiles (Join-Path $script:Root 'bin-Mega')) '' 'rubbish bin'

New-Case 'free up space first'
Add-SavedAccount
[void](Add-File $script:Drive 'old.bin' ('x' * 900))
$file = Add-File $script:Files 'new.bin' ('y' * 600)
$run = Invoke-Wizard @('1', 'n', '', '', 'y', 'd1', '2', 'y', '', 'y', 'n') $file -Total 1000
Assert-Equal $run.Code 0 'exit code'
Assert ($run.Output.Contains('Note: this upload is 600B but MEGA has only 100B free.')) 'warns about the space'
Assert ($run.Output.Contains('There is enough space now: 1000B free.')) 'sees the freed space'
Assert-Equal (Get-DriveFiles) 'new.bin' 'what is left'

New-Case 'existing file and bad destination'
Add-SavedAccount
[void](Add-File $script:Drive 'a.txt' 'old')
$file = Add-File $script:Files 'a.txt' 'new'
$run = Invoke-Wizard @('1', 'n', '../up', 'Mega:/', '', 'n', 'x/y', 'b.txt', 'y', 'n') $file
Assert-Equal $run.Code 0 'exit code'
Assert ($run.Output.Contains('Use a path inside the MEGA remote.')) 'refuses a path outside the drive'
Assert ($run.Output.Contains('Use a name without slashes.')) 'refuses slashes in the name'
Assert-Equal ([IO.File]::ReadAllText((Join-Path $script:Drive 'a.txt'))) 'old' 'kept file'
Assert-Equal ([IO.File]::ReadAllText((Join-Path $script:Drive 'b.txt'))) 'new' 'renamed upload'

New-Case 'missing path'
Add-SavedAccount
$run = Invoke-Wizard @('1', 'n') (Join-Path $script:Files 'missing.txt')
Assert-Equal $run.Code 1 'exit code'
Assert ($run.Output.Contains('That path does not exist.')) 'says so'

if ($Target -eq 'windows') { . (Join-Path $PSScriptRoot 'windows.ps1') }

Remove-Item -LiteralPath $WorkDir -Recurse -Force -ErrorAction SilentlyContinue
Write-Host "$script:Passed checks passed, $script:Failed failed."
if ($script:Failed -gt 0) { exit 1 }
exit 0
