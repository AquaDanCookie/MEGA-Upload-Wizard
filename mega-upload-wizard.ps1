# Uploads one file or folder to MEGA and returns a public share link.
# This is the Windows version of mega-upload-wizard.fish. It runs in Windows
# PowerShell 5.1 and in PowerShell 7.
param([string]$Path)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'

$script:Utf8 = New-Object System.Text.UTF8Encoding($false)
$script:DataDir = Join-Path $env:LOCALAPPDATA 'mega-upload-wizard'
$script:CacheDir = Join-Path $script:DataDir 'cache'
$script:TempDir = $null
$script:PipedInput = [Console]::IsInputRedirected
$script:InputReader = $null

$script:Rclone = $null
$script:MegaClient = $null
$script:Remote = ''
$script:FreeBytes = $null
$script:AboutTotal = $null
$script:AboutUsed = $null
$script:AboutFree = $null
$script:DriveIndex = $null
$script:ListedBytes = [long]0
$script:FolderLink = ''

$script:Source = ''
$script:SourceKind = ''
$script:SourceBytes = $null
$script:FolderMode = ''
$script:DestRel = ''
$script:DestCreate = $false
$script:UploadName = ''
$script:Target = ''
$script:Overwrite = $false

function Write-Text([string]$Text = '') {
    Write-Host $Text
}

# MEGA allows control characters in names, which could move the cursor or recolour the window.
function Get-SafeText([string]$Text) {
    return ($Text -replace '[\x00-\x1f\x7f-\x9f]', '?')
}

function Write-Heading([string]$Text) {
    Write-Host ''
    Write-Host $Text -ForegroundColor Cyan
}

function Read-Answer([string]$Prompt) {
    Write-Host $Prompt -NoNewline
    if ($script:PipedInput) {
        $line = $script:InputReader.ReadLine()
        Write-Host ''
        return $line
    }
    return $Host.UI.ReadLine()
}

function Read-Secret([string]$Prompt) {
    if ($script:PipedInput) {
        return (Read-Answer $Prompt)
    }
    Write-Host $Prompt -NoNewline
    $secure = $Host.UI.ReadLineAsSecureString()
    if ($null -eq $secure) {
        return $null
    }
    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
    } finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
        $secure.Dispose()
    }
}

function Exit-Wizard([int]$Code) {
    Write-Host ''
    if (-not $script:PipedInput) {
        [void](Read-Answer 'Press Enter to close...')
    }
    exit $Code
}

function Stop-WithError([string]$Message) {
    Write-Host ''
    Write-Host "Error: $Message" -ForegroundColor Red
    Exit-Wizard 1
}

function Stop-Cancelled([string]$Message) {
    Write-Host ''
    Write-Host $Message
    Exit-Wizard 0
}

function Read-Required([string]$Prompt) {
    $answer = Read-Answer $Prompt
    if ($null -eq $answer) {
        Stop-WithError 'No input received.'
    }
    return ([string]$answer).Trim()
}

function Confirm-Choice([string]$Prompt, [bool]$Default) {
    while ($true) {
        $answer = (Read-Required "$Prompt ").ToLowerInvariant()
        if ($answer -eq '') { return $Default }
        if ($answer -eq 'y' -or $answer -eq 'yes') { return $true }
        if ($answer -eq 'n' -or $answer -eq 'no') { return $false }
        Write-Text 'Answer y or n.'
    }
}

function Test-NumberInRange([string]$Text, [int]$Count) {
    $number = [long]0
    if ($Text -notmatch '^[0-9]+$' -or -not [long]::TryParse($Text, [ref]$number)) {
        return $false
    }
    return ($number -ge 1 -and $number -le $Count)
}

# Rounds up like numfmt on Linux, so both versions print the same sizes.
function Get-BytesLabel($Bytes) {
    if ($null -eq $Bytes) { return 'unknown' }
    $units = @('', 'Ki', 'Mi', 'Gi', 'Ti', 'Pi', 'Ei')
    $value = [decimal]$Bytes
    $power = 0
    while ($value -ge 1024 -and $power -lt 6) {
        $value = $value / 1024
        $power++
    }
    if ($power -eq 0) { return ('{0}B' -f [long]$Bytes) }
    if ($value -lt 10) {
        $value = [Math]::Ceiling($value * 10) / 10
    } else {
        $value = [Math]::Ceiling($value)
    }
    if ($value -ge 1024) {
        $value = $value / 1024
        $power++
    }
    $format = '0'
    if ($value -lt 10) { $format = '0.0' }
    return $value.ToString($format, [Globalization.CultureInfo]::InvariantCulture) + $units[$power] + 'B'
}

function Test-ExceedsFree($Bytes) {
    if ($null -eq $Bytes -or $null -eq $script:FreeBytes) { return $false }
    return ([long]$Bytes -gt [long]$script:FreeBytes)
}

# Windows passes one command line, not a list, so each argument needs the quoting that programs undo at start-up.
function ConvertTo-NativeArgument([string]$Value) {
    if ($Value -ne '' -and $Value -notmatch '[\s"]') { return $Value }
    $escaped = $Value -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)\z', '$1$1'
    return '"' + $escaped + '"'
}

function New-NativeStartInfo([string]$File, [string[]]$Arguments) {
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $File
    $info.Arguments = (@($Arguments | ForEach-Object { ConvertTo-NativeArgument $_ }) -join ' ')
    $info.UseShellExecute = $false
    $info.WorkingDirectory = (Get-Location -PSProvider FileSystem).ProviderPath
    return $info
}

function Stop-Native($Process) {
    try {
        if (-not $Process.HasExited) { $Process.Kill() }
    } catch {
        Write-Verbose 'The program had already ended.'
    }
}

# Runs a program and collects its output. -Interactive leaves the keyboard connected, -Echo also shows the output.
function Invoke-Captured {
    param(
        [string]$File,
        [string[]]$Arguments,
        [int]$TimeoutSeconds = 0,
        [switch]$Interactive,
        [switch]$Echo
    )
    $info = New-NativeStartInfo $File $Arguments
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.RedirectStandardInput = -not $Interactive
    $info.StandardOutputEncoding = $script:Utf8
    $info.StandardErrorEncoding = $script:Utf8
    $process = [Diagnostics.Process]::Start($info)
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $timedOut = $false
    try {
        if (-not $Interactive) { $process.StandardInput.Close() }
        $streams = @(
            @{ Reader = $process.StandardOutput; Text = New-Object Text.StringBuilder; Buffer = New-Object char[] 32768; Task = $null }
            @{ Reader = $process.StandardError; Text = New-Object Text.StringBuilder; Buffer = New-Object char[] 32768; Task = $null }
        )
        $open = @($streams)
        while ($open.Count -gt 0) {
            foreach ($stream in $open) {
                if ($null -eq $stream.Task) {
                    $stream.Task = $stream.Reader.ReadAsync($stream.Buffer, 0, $stream.Buffer.Length)
                }
            }
            $tasks = [Threading.Tasks.Task[]]@($open | ForEach-Object { $_.Task })
            $index = [Threading.Tasks.Task]::WaitAny($tasks, 500)
            if ($index -ge 0) {
                $stream = $open[$index]
                $length = 0
                if (-not $stream.Task.IsFaulted) { $length = $stream.Task.Result }
                $stream.Task = $null
                if ($length -eq 0) {
                    $open = @($open | Where-Object { -not [object]::ReferenceEquals($_, $stream) })
                } else {
                    [void]$stream.Text.Append($stream.Buffer, 0, $length)
                    if ($Echo) { Write-Host (New-Object string($stream.Buffer, 0, $length)) -NoNewline }
                }
            } elseif ($process.HasExited) {
                # The MEGAcmd server inherits these pipes and keeps them open after the client ends.
                break
            }
            if ($TimeoutSeconds -gt 0 -and $clock.Elapsed.TotalSeconds -gt $TimeoutSeconds) {
                $timedOut = $true
                break
            }
        }
        while (-not $timedOut -and -not $process.WaitForExit(200)) {
            if ($TimeoutSeconds -gt 0 -and $clock.Elapsed.TotalSeconds -gt $TimeoutSeconds) { $timedOut = $true }
        }
    } finally {
        Stop-Native $process
    }
    $code = 124
    if (-not $timedOut) { $code = $process.ExitCode }
    return [pscustomobject]@{
        Code   = $code
        Output = $streams[0].Text.ToString()
        Error  = $streams[1].Text.ToString()
    }
}

# Runs a program that draws in this window itself, such as an upload with progress.
function Invoke-Attached([string]$File, [string[]]$Arguments, [int]$TimeoutSeconds = 0) {
    $process = [Diagnostics.Process]::Start((New-NativeStartInfo $File $Arguments))
    $clock = [Diagnostics.Stopwatch]::StartNew()
    try {
        while (-not $process.WaitForExit(200)) {
            if ($TimeoutSeconds -gt 0 -and $clock.Elapsed.TotalSeconds -gt $TimeoutSeconds) { return 124 }
        }
        return $process.ExitCode
    } finally {
        Stop-Native $process
    }
}

function Invoke-Rclone([string[]]$Arguments) {
    return (Invoke-Captured -File $script:Rclone -Arguments $Arguments)
}

function Split-Lines([string]$Text) {
    foreach ($line in $Text.Split([char]10)) {
        $line = $line.TrimEnd([char]13)
        if ($line -ne '') { $line }
    }
}

function Get-LastLine([string]$Text) {
    $lines = @(Split-Lines $Text)
    if ($lines.Count -eq 0) { return '' }
    return $lines[$lines.Count - 1].Trim()
}

# winget can add rclone after this window's PATH was read, so its own folders are checked too.
function Find-Rclone {
    $command = Get-Command 'rclone.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Path }
    $winget = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet'
    $places = @(
        (Join-Path $winget 'Links\rclone.exe')
        (Join-Path $winget 'Packages\Rclone.Rclone_*\rclone-*\rclone.exe')
    )
    foreach ($place in $places) {
        $found = Get-Item -Path $place -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($found) { return $found.FullName }
    }
    return $null
}

# The mega-*.bat files only call this program, and calling it directly keeps cmd.exe from changing the arguments.
function Find-MegaClient {
    foreach ($base in @($env:LOCALAPPDATA, $env:ProgramFiles)) {
        if ($base) {
            $file = Join-Path (Join-Path $base 'MEGAcmd') 'MEGAclient.exe'
            if (Test-Path -LiteralPath $file -PathType Leaf) { return $file }
        }
    }
    $command = Get-Command 'MEGAclient.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Path }
    return $null
}

function Get-RemoteNames {
    foreach ($line in (Split-Lines (Invoke-Rclone @('listremotes')).Output)) {
        $line -replace ':\s*$', ''
    }
}

function Find-MegaRemotes {
    foreach ($remote in @(Get-RemoteNames)) {
        $config = (Invoke-Rclone @('config', 'show', $remote)).Output
        if ($config -cmatch '(?m)^type = mega\s*$') {
            # rclone reads a one-letter remote as a drive, so deleting from "c:" would delete local files.
            if ($remote -match '^[A-Za-z]$') {
                Write-Host "The remote '$remote' is left out because Windows reads ${remote}: as a drive. Rename it with 'rclone config'." -ForegroundColor Yellow
            } else {
                $remote
            }
        }
    }
}

function Get-ConfigPath {
    return (Get-LastLine (Invoke-Rclone @('config', 'file')).Output)
}

function Get-ConfigValue([string]$Remote, [string]$Key) {
    $file = Get-ConfigPath
    if ($file -eq '' -or -not (Test-Path -LiteralPath $file -PathType Leaf)) { return '' }
    $section = ''
    $start = "$Key = "
    foreach ($line in [IO.File]::ReadAllLines($file)) {
        if ($line.StartsWith('[') -and $line.TrimEnd().EndsWith(']')) {
            $line = $line.TrimEnd()
            $section = $line.Substring(1, $line.Length - 2)
        } elseif ($section -ceq $Remote -and $line.StartsWith($start, [StringComparison]::Ordinal)) {
            return $line.Substring($start.Length)
        }
    }
    return ''
}

function Get-SavedPassword([string]$Remote) {
    $obscured = Get-ConfigValue $Remote 'pass'
    if ($obscured -eq '') { return '' }
    $result = Invoke-Rclone @('reveal', '--', $obscured)
    if ($result.Code -ne 0) { return '' }
    return ($result.Output -replace '\r?\n\z', '')
}

# An empty saved password means the account is logged out.
function Test-LoggedOut([string]$Remote) {
    return ((Get-SavedPassword $Remote) -eq '')
}

function Clear-SavedLogin([string]$Remote) {
    return ((Invoke-Rclone @('config', 'update', $Remote, 'pass=', 'session_id=', 'master_key=')).Code -eq 0)
}

function Test-Connection([string]$Remote) {
    return ((Invoke-Rclone @('about', "${Remote}:", '--json')).Code -eq 0)
}

function Get-MegaCmdUser {
    if (-not $script:MegaClient) { return '' }
    $result = Invoke-Captured -File $script:MegaClient -Arguments @('whoami') -TimeoutSeconds 60
    $match = [regex]::Match(($result.Output -replace '\x00', ''), 'Account e-mail: (\S+)')
    if ($match.Success) { return $match.Groups[1].Value }
    return ''
}

function Disconnect-MegaCmd {
    return ((Invoke-Captured -File $script:MegaClient -Arguments @('logout') -TimeoutSeconds 60).Code -eq 0)
}

# MEGAcmd holds a single login of its own, separate from rclone's accounts.
function Use-MegaCmdAccount([string]$Remote) {
    $email = Get-ConfigValue $Remote 'user'
    if ($email -eq '') { return $false }
    $current = Get-MegaCmdUser
    if ($current -ne '') {
        if ($email -eq $current) { return $true }
        if (-not (Confirm-Choice "MEGAcmd is logged in as $current. Switch it to ${email}? Any MEGAcmd syncs are removed. (y/n) [y]:" $true)) {
            return $false
        }
        [void](Disconnect-MegaCmd)
    }
    $password = Get-SavedPassword $Remote
    if ($password -eq '') { return $false }
    Write-Text "Logging MEGAcmd in as $email. This can take a minute."
    [void](Invoke-Attached $script:MegaClient @('login', $email, $password) 300)
    return ($email -eq (Get-MegaCmdUser))
}

function New-MegaCmdFolderLink([string]$RemotePath) {
    $script:FolderLink = ''
    $pattern = 'https://mega\.nz/folder/[A-Za-z0-9_-]+#[A-Za-z0-9_-]+'
    foreach ($attempt in 1..3) {
        # -Echo keeps MEGAcmd's first-export copyright question visible.
        $result = Invoke-Captured -File $script:MegaClient -Arguments @('export', '-a', $RemotePath) -TimeoutSeconds 180 -Interactive -Echo
        $text = ($result.Output + $result.Error) -replace '\x00', ''
        $match = [regex]::Match($text, $pattern)
        # -a fails on an already shared folder, so read the existing link.
        if (-not $match.Success -and $text.Contains('already exported')) {
            Write-Text 'This folder was already shared, so its existing link is used.'
            $existing = Invoke-Captured -File $script:MegaClient -Arguments @('export', $RemotePath) -TimeoutSeconds 60
            foreach ($line in @(Split-Lines ($existing.Output -replace '\x00', ''))) {
                if ($line.StartsWith("$RemotePath (folder, ", [StringComparison]::Ordinal)) {
                    $match = [regex]::Match($line, $pattern)
                }
            }
        }
        if ($match.Success) {
            $script:FolderLink = $match.Value
            return $true
        }
        if ($attempt -lt 3) { Start-Sleep -Seconds 5 }
    }
    return $false
}

# Windows limits a command line to 32767 characters, so a large folder is merged in several calls.
function Send-MegaCmdEntries([string]$Folder, [string]$RemotePath) {
    $batch = New-Object Collections.Generic.List[string]
    $length = 0
    $entries = @([IO.Directory]::GetFileSystemEntries($Folder))
    for ($i = 0; $i -lt $entries.Count; $i++) {
        $batch.Add($entries[$i])
        $length += $entries[$i].Length + 3
        $last = ($i -eq $entries.Count - 1)
        if ($last -or $length + $entries[$i + 1].Length -gt 24000) {
            $code = Invoke-Attached $script:MegaClient (@('put', '-c') + $batch.ToArray() + @("$RemotePath/"))
            if ($code -ne 0) { return $code }
            $batch.Clear()
            $length = 0
        }
    }
    return 0
}

function Disconnect-Account([string]$Remote) {
    $config = Get-ConfigPath
    $backup = "$config.bak-" + (Get-Date -Format 'yyyyMMdd-HHmmss')
    try {
        Copy-Item -LiteralPath $config -Destination $backup
    } catch {
        Write-Text 'Could not back up the rclone config. Nothing was changed.'
        return
    }
    if (-not (Clear-SavedLogin $Remote)) {
        Write-Text "Could not log out of $Remote. The config backup is at $backup"
        return
    }
    Write-Text "Logged out of $Remote. Its saved password was removed."
    Write-Text "Config backup: $backup"
    $email = Get-ConfigValue $Remote 'user'
    $current = Get-MegaCmdUser
    if ($current -ne '' -and $email -eq $current) {
        if (Disconnect-MegaCmd) { Write-Text "Logged MEGAcmd out of $current too." }
    }
}

function Connect-Account([string]$Remote) {
    Write-Heading "Log in to $Remote"
    $password = Read-Secret 'MEGA password: '
    if ([string]::IsNullOrEmpty($password)) {
        Write-Text 'No password entered.'
        return $false
    }
    [void](Invoke-Rclone @('config', 'password', $Remote, 'pass', '--', $password))
    if (-not (Test-Connection $Remote)) {
        [void](Clear-SavedLogin $Remote)
        Write-Text "Could not log in to $Remote. Check the password and try again."
        return $false
    }
    Write-Text "Logged in to $Remote."
    return $true
}

function Read-Index([int]$Count, [string]$Prompt) {
    while ($true) {
        $answer = Read-Answer $Prompt
        if ([string]::IsNullOrWhiteSpace($answer)) { return 0 }
        $answer = $answer.Trim()
        if (Test-NumberInRange $answer $Count) { return [int]$answer }
        Write-Text "Enter a number from 1 to $Count, or press Enter to go back."
    }
}

function Add-Account {
    Write-Heading 'Add a MEGA account'
    $email = ([string](Read-Answer 'MEGA email: ')).Trim()
    if ($email -notmatch '^[^@\s]+@[^@\s]+\.[^@\s]+$') {
        Write-Text 'Enter the email address used for MEGA.'
        return $false
    }
    $password = Read-Secret 'MEGA password: '
    if ([string]::IsNullOrEmpty($password)) {
        Write-Text 'No password entered.'
        return $false
    }

    $name = 'Mega'
    $taken = @(Get-RemoteNames)
    $suffix = 2
    while ($taken -contains $name) {
        $name = "Mega$suffix"
        $suffix++
    }

    # Without --obscure, rclone stores some long passwords as they are because they look obscured already.
    $created = Invoke-Rclone @('config', 'create', $name, 'mega', "user=$email", "pass=$password", '--obscure')
    if ($created.Code -ne 0) {
        Write-Text 'Could not save the account.'
        return $false
    }
    if (-not (Test-Connection $name)) {
        [void](Invoke-Rclone @('config', 'delete', $name))
        Write-Text "Could not log in to $email. Check the email and password and try again."
        return $false
    }
    Write-Text "Added and logged in to $name as $email."
    $script:Remote = $name
    return $true
}

function Update-About([string]$Remote) {
    $script:AboutTotal = $null
    $script:AboutUsed = $null
    $script:AboutFree = $null
    $json = (Invoke-Rclone @('about', "${Remote}:", '--json')).Output
    if ($json.Trim() -eq '') { return $false }
    $match = [regex]::Match($json, '"total"\s*:\s*([0-9]+)')
    if ($match.Success) { $script:AboutTotal = [long]$match.Groups[1].Value }
    $match = [regex]::Match($json, '"used"\s*:\s*([0-9]+)')
    if ($match.Success) { $script:AboutUsed = [long]$match.Groups[1].Value }
    $match = [regex]::Match($json, '"free"\s*:\s*([0-9]+)')
    if ($match.Success) { $script:AboutFree = [long]$match.Groups[1].Value }
    return $true
}

function Get-FolderNode($Index, [string]$FolderPath) {
    $node = $null
    if ($Index.TryGetValue($FolderPath, [ref]$node)) { return $node }
    $slash = $FolderPath.LastIndexOf('/')
    $parentPath = ''
    if ($slash -ge 0) { $parentPath = $FolderPath.Substring(0, $slash) }
    # MEGA names are case-sensitive, so the lookups must be too.
    $node = [pscustomobject]@{
        Name    = $FolderPath.Substring($slash + 1)
        Path    = $FolderPath
        Parent  = $null
        Depth   = 0
        Size    = [long]0
        Count   = 0
        Date    = '-'
        Folders = New-Object Collections.Generic.List[object]
        Files   = New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    }
    $Index.Add($FolderPath, $node)
    if ($FolderPath -ne '') {
        $node.Parent = Get-FolderNode $Index $parentPath
        $node.Depth = $node.Parent.Depth + 1
        $node.Parent.Folders.Add($node)
    }
    return $node
}

function New-DriveIndex([string]$Listing) {
    $index = New-Object 'Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
    [void](Get-FolderNode $index '')
    foreach ($line in $Listing.Split([char]10)) {
        $first = $line.IndexOf([char]9)
        $last = $line.LastIndexOf([char]9)
        if ($first -lt 1 -or $last -le $first) { continue }
        $size = [long]0
        if (-not [long]::TryParse($line.Substring(0, $first), [ref]$size)) { continue }
        $size = [Math]::Max($size, [long]0)
        $item = $line.Substring($first + 1, $last - $first - 1)
        $date = $line.Substring($last + 1).Trim()
        if ($date.Length -gt 10) { $date = $date.Substring(0, 10) }
        if ($item.EndsWith('/')) {
            (Get-FolderNode $index $item.Substring(0, $item.Length - 1)).Date = $date
            continue
        }
        $slash = $item.LastIndexOf('/')
        $parentPath = ''
        if ($slash -ge 0) { $parentPath = $item.Substring(0, $slash) }
        $parent = Get-FolderNode $index $parentPath
        $parent.Size += $size
        $parent.Count++
        $name = $item.Substring($slash + 1)
        $known = $null
        if ($parent.Files.TryGetValue($name, [ref]$known)) {
            $known.Size += $size
            $known.Date = $date
        } else {
            $parent.Files.Add($name, [pscustomobject]@{ Kind = 'f'; Size = $size; Count = 0; Date = $date; Name = $name })
        }
    }
    foreach ($node in @($index.Values | Sort-Object -Property Depth -Descending)) {
        if ($null -ne $node.Parent) {
            $node.Parent.Size += $node.Size
            $node.Parent.Count += $node.Count
        }
    }
    return , $index
}

# The whole drive is listed once and browsed from memory, so moving
# between folders does not wait on MEGA.
function Update-Listing([string]$Remote) {
    Write-Text "Reading the file list of ${Remote}:. This can take a moment."
    $result = Invoke-Rclone @('lsf', "${Remote}:", '-R', '--format', 'spt', '--separator', "`t")
    if ($result.Code -ne 0) { return $false }
    $script:DriveIndex = New-DriveIndex $result.Output
    $script:ListedBytes = $script:DriveIndex[''].Size
    return $true
}

# Largest first. Folder sizes include everything inside them.
function Get-DriveEntries([string]$FolderPath) {
    $node = $null
    if (-not $script:DriveIndex.TryGetValue($FolderPath, [ref]$node)) { return }
    $entries = @(
        foreach ($folder in $node.Folders) {
            [pscustomobject]@{ Kind = 'd'; Size = $folder.Size; Count = $folder.Count; Date = $folder.Date; Name = $folder.Name }
        }
        $node.Files.Values
    )
    $entries | Sort-Object -Property @{ Expression = 'Size'; Descending = $true }, @{ Expression = 'Name'; Descending = $false }
}

function Get-FilesLabel([int]$Count) {
    if ($Count -eq 1) { return '1 file' }
    return "$Count files"
}

function Get-ItemLabel($Item) {
    $name = Get-SafeText $Item.Name
    $size = Get-BytesLabel $Item.Size
    if ($Item.Kind -eq 'd') { return "$name/  ($(Get-FilesLabel $Item.Count), $size)" }
    return "$name  ($size)"
}

# Turns "2 4-6" into 2 4 5 6. Returns nothing for anything outside 1..count.
function Get-Selection([int]$Count, [string]$Text) {
    $picked = New-Object Collections.Generic.List[int]
    foreach ($token in @($Text -split '[\s,]+' | Where-Object { $_ -ne '' })) {
        if ($token -notmatch '^([0-9]+)(?:-([0-9]+))?$') { return }
        $from = $Matches[1]
        $to = $from
        if ($Matches.ContainsKey(2)) { $to = $Matches[2] }
        if (-not (Test-NumberInRange $from $Count) -or -not (Test-NumberInRange $to $Count)) { return }
        if ([int]$from -gt [int]$to) { return }
        foreach ($i in ([int]$from)..([int]$to)) {
            if (-not $picked.Contains($i)) { $picked.Add($i) }
        }
    }
    $picked.ToArray()
}

function Write-LastError([string]$ErrorText, [string]$Indent) {
    $message = Get-LastLine $ErrorText
    if ($message -ne '') { Write-Text ($Indent + (Get-SafeText $message)) }
}

function Remove-DriveItems([string]$Remote, [string]$Prefix, [object[]]$Items) {
    $total = [long]0
    foreach ($item in $Items) { $total += $item.Size }
    $label = Get-BytesLabel $total
    $noun = 'items'
    if ($Items.Count -eq 1) { $noun = 'item' }

    Write-Heading "Delete from ${Remote}:/$(Get-SafeText $Prefix)"
    foreach ($item in $Items) { Write-Text "  $(Get-ItemLabel $item)" }
    Write-Text "Total: $label"
    Write-Text
    Write-Text '  1. Move to the MEGA rubbish bin (can be restored in MEGA web, but still uses storage until the bin is emptied)'
    Write-Text '  2. Delete permanently (frees the space now, cannot be undone)'

    $permanent = $null
    while ($null -eq $permanent) {
        $answer = Read-Required 'Choice (Enter to cancel): '
        if ($answer -eq '') {
            Write-Text 'Nothing was deleted.'
            return $false
        } elseif ($answer -eq '1') {
            $permanent = $false
        } elseif ($answer -eq '2') {
            if (-not (Confirm-Choice "Permanently delete $($Items.Count) $noun ($label)? This cannot be undone. (y/n) [n]:" $false)) {
                Write-Text 'Nothing was deleted.'
                return $false
            }
            $permanent = $true
        } else {
            Write-Text 'Answer 1 or 2, or press Enter to cancel.'
        }
    }

    $failed = 0
    foreach ($item in $Items) {
        $shown = Get-SafeText $item.Name
        $command = 'deletefile'
        if ($item.Kind -eq 'd') {
            $shown = "$shown/"
            $command = 'purge'
        }
        $arguments = @($command)
        if ($permanent) { $arguments += '--mega-hard-delete' }
        $arguments += "${Remote}:$Prefix$($item.Name)"
        Write-Host "  Deleting $shown ... " -NoNewline
        $result = Invoke-Rclone $arguments
        if ($result.Code -eq 0) {
            Write-Text 'done'
        } else {
            $failed++
            Write-Text 'failed'
            Write-LastError $result.Error '    '
        }
    }

    if ($failed -gt 0) {
        Write-Host "$failed of $($Items.Count) could not be deleted." -ForegroundColor Yellow
    }
    if (-not $permanent) {
        Write-Text 'Moved to the rubbish bin. Type e to empty it and free the space.'
    }
    return $true
}

function Clear-RubbishBin([string]$Remote) {
    Write-Text "This permanently deletes everything in the rubbish bin of $Remote, including things deleted earlier in MEGA web or the MEGA apps."
    if (-not (Confirm-Choice 'Empty the rubbish bin? (y/n) [n]:' $false)) {
        Write-Text 'The rubbish bin was not emptied.'
        return $false
    }
    Write-Text 'Emptying the rubbish bin...'
    $result = Invoke-Rclone @('cleanup', "${Remote}:")
    if ($result.Code -ne 0) {
        Write-Text 'Could not empty the rubbish bin.'
        Write-LastError $result.Error '  '
        return $false
    }
    Write-Text 'Rubbish bin emptied.'
    return $true
}

# Lists what is saved on the drive and lets you open folders and delete items.
function Show-Drive([string]$Remote, [string]$DoneLabel) {
    $rel = ''
    $page = 1
    $pageSize = 20
    $reload = $true
    $otherBytes = $null

    while ($true) {
        if ($reload) {
            if (-not (Update-Listing $Remote)) {
                Write-Text "Could not read the files on ${Remote}:. Check the connection and try again."
                return
            }
            [void](Update-About $Remote)
            $otherBytes = $null
            if ($null -ne $script:AboutUsed -and $script:AboutUsed - $script:ListedBytes -gt 1048576) {
                $otherBytes = $script:AboutUsed - $script:ListedBytes
            }
            $reload = $false
        }

        $prefix = ''
        if ($rel -ne '') { $prefix = "$rel/" }
        $entries = @(Get-DriveEntries $rel)
        $total = $entries.Count
        $pages = [Math]::Max(1, [int][Math]::Ceiling($total / $pageSize))
        if ($page -gt $pages) { $page = $pages }

        Write-Heading "Files on ${Remote}:/$(Get-SafeText $rel)"
        if ($null -ne $script:AboutUsed -and $null -ne $script:AboutTotal) {
            Write-Text "$(Get-BytesLabel $script:AboutUsed) used of $(Get-BytesLabel $script:AboutTotal), $(Get-BytesLabel $script:AboutFree) free."
        }
        if ($rel -eq '' -and $null -ne $otherBytes) {
            Write-Text "$(Get-BytesLabel $otherBytes) of that is not in your files. It is usually the rubbish bin or older file versions."
        }
        Write-Text

        if ($total -eq 0) {
            Write-Text '  This folder is empty.'
        } else {
            $row = '  {0,5}  {1,9}  {2,-10}  {3}'
            Write-Text ($row -f '#', 'Size', 'Modified', 'Name')
            $last = [Math]::Min($page * $pageSize, $total)
            for ($i = ($page - 1) * $pageSize + 1; $i -le $last; $i++) {
                $entry = $entries[$i - 1]
                $name = Get-SafeText $entry.Name
                if ($entry.Kind -eq 'd') { $name = "$name/  ($(Get-FilesLabel $entry.Count))" }
                Write-Text ($row -f "$i.", (Get-BytesLabel $entry.Size), $entry.Date, $name)
            }
            if ($pages -gt 1) {
                Write-Text
                Write-Text "  Page $page of $pages, $total items in this folder."
            }
        }

        Write-Text
        Write-Text 'Type a folder number to open it, or:'
        $row = '  {0,-9} {1,-23} {2,-3} {3}'
        Write-Text ($row -f 'd 2 4-6', 'delete items', 'u', 'up one folder')
        if ($pages -gt 1) {
            Write-Text ($row -f 'n / p', 'next / previous page', 'r', 'reload the list')
        } else {
            Write-Text ('  {0,-9} {1}' -f 'r', 'reload the list')
        }
        Write-Text ($row -f 'e', 'empty the rubbish bin', 'q', 'quit')
        Write-Text ('  {0,-9} {1}' -f 'Enter', $DoneLabel)

        $answer = (Read-Required 'Choice: ').ToLowerInvariant()

        if ($answer -eq '') {
            return
        } elseif ($answer -in @('q', 'quit')) {
            Stop-Cancelled 'Closed. Nothing was uploaded.'
        } elseif ($answer -in @('u', 'up', '..')) {
            if ($rel -eq '') {
                Write-Text 'Already at the top of the drive.'
            } else {
                $rel = $rel.Substring(0, [Math]::Max(0, $rel.LastIndexOf('/')))
                $page = 1
            }
        } elseif ($answer -in @('n', 'next')) {
            if ($page -lt $pages) { $page++ } else { Write-Text 'This is the last page.' }
        } elseif ($answer -in @('p', 'prev', 'previous')) {
            if ($page -gt 1) { $page-- } else { Write-Text 'This is the first page.' }
        } elseif ($answer -in @('r', 'reload', 'refresh')) {
            $reload = $true
        } elseif ($answer -eq 'e') {
            if (Clear-RubbishBin $Remote) { $reload = $true }
        } elseif ($answer.StartsWith('d')) {
            $selection = $answer -replace '^d(el(ete)?)?\s*', ''
            if ($selection -eq '') {
                $selection = Read-Required 'Delete which items? Numbers like 3 or 2-5 (Enter to cancel): '
                if ($selection -eq '') { continue }
            }
            $picked = @(Get-Selection $total $selection)
            if ($picked.Count -eq 0) {
                Write-Text 'Use numbers from the list, like d 3 or d 2-5.'
                continue
            }
            $items = @($picked | ForEach-Object { $entries[$_ - 1] })
            if (Remove-DriveItems $Remote $prefix $items) { $reload = $true }
        } elseif (Test-NumberInRange $answer $total) {
            $entry = $entries[[int]$answer - 1]
            if ($entry.Kind -eq 'd') {
                $rel = "$prefix$($entry.Name)"
                $page = 1
            } else {
                Write-Text "$(Get-SafeText $entry.Name) is a file. Type d $answer to delete it."
            }
        } else {
            Write-Text 'Type a number from the list or one of the letters above.'
        }
    }
}

# Opens the drive browser until the upload fits or you stop.
function Request-Space($Bytes) {
    while (Test-ExceedsFree $Bytes) {
        if (-not (Confirm-Choice 'Open the drive to free up space? (y/n) [y]:' $true)) { return $false }
        Show-Drive $script:Remote 'go back to the upload'
        if ($null -ne $script:AboutFree) { $script:FreeBytes = $script:AboutFree }
        $free = Get-BytesLabel $script:FreeBytes
        if (Test-ExceedsFree $Bytes) {
            Write-Text "Still not enough space: the upload needs $(Get-BytesLabel $Bytes) and $free is free."
        } else {
            Write-Text "There is enough space now: $free free."
        }
    }
    return $true
}

function Select-Remote {
    while ($true) {
        $remotes = @(Find-MegaRemotes)
        Write-Heading 'MEGA account'
        if ($remotes.Count -eq 0) { Write-Text 'No MEGA accounts are set up yet.' }
        for ($i = 0; $i -lt $remotes.Count; $i++) {
            $label = $remotes[$i]
            if (Test-LoggedOut $remotes[$i]) { $label = "$label (logged out)" }
            Write-Text "  $($i + 1). $label"
        }
        Write-Text '  a. Add a MEGA account'
        $default = 'a'
        if ($remotes.Count -gt 0) {
            Write-Text "  v. View or clean up an account's files"
            Write-Text '  l. Log out of an account'
            $default = '1'
        }

        $answer = (Read-Required "Choose account [$default]: ").ToLowerInvariant()
        if ($answer -eq '') { $answer = $default }

        if ($answer -in @('a', 'add')) {
            if (Add-Account) { return }
        } elseif ($answer -in @('v', 'view')) {
            if ($remotes.Count -eq 0) {
                Write-Text 'No MEGA accounts to view.'
                continue
            }
            $index = Read-Index $remotes.Count 'View which account? Number, or Enter to go back: '
            if ($index -eq 0) { continue }
            $chosen = $remotes[$index - 1]
            if ((Test-LoggedOut $chosen) -and -not (Connect-Account $chosen)) { continue }
            Show-Drive $chosen 'go back to the account list'
        } elseif ($answer -in @('l', 'logout')) {
            if ($remotes.Count -eq 0) {
                Write-Text 'No MEGA accounts to log out of.'
                continue
            }
            $index = Read-Index $remotes.Count 'Log out of which account? Number, or Enter to go back: '
            if ($index -eq 0) { continue }
            $chosen = $remotes[$index - 1]
            if (Confirm-Choice "Log out of ${chosen}? Its saved password is removed from rclone.conf, and a backup is kept. (y/n) [n]:" $false) {
                Disconnect-Account $chosen
            }
        } elseif (Test-NumberInRange $answer $remotes.Count) {
            $chosen = $remotes[[int]$answer - 1]
            if ((Test-LoggedOut $chosen) -and -not (Connect-Account $chosen)) { continue }
            $script:Remote = $chosen
            return
        } else {
            Write-Text 'Choose a number, a to add, v to view files, or l to log out.'
        }
    }
}

# Returns nothing when the path leaves the drive.
function ConvertTo-RemotePath([string]$Text) {
    $rel = $Text.Trim()
    if ($rel.StartsWith("$($script:Remote):", [StringComparison]::Ordinal)) {
        $rel = $rel.Substring($script:Remote.Length + 1)
    }
    $rel = ($rel -replace '[\\/]+', '/').Trim('/')
    if ($rel -match '(^|/)\.\.?(/|$)') { return $null }
    return $rel
}

function Join-RemotePath([string]$Rel, [string]$Name) {
    return (@($Rel, $Name) | Where-Object { $_ -ne '' }) -join '/'
}

function Test-RemoteFolder([string]$Rel) {
    if ($Rel -eq '') { return $true }
    return ((Invoke-Rclone @('lsf', "$($script:Remote):$Rel", '--max-depth', '1')).Code -eq 0)
}

function Test-RemoteFile([string]$Rel, [string]$Name) {
    $result = Invoke-Rclone @('lsf', "$($script:Remote):$Rel", '--files-only', '--max-depth', '1')
    return (@(Split-Lines $result.Output) -ccontains $Name)
}

function Get-ShareLink([string]$RemotePath) {
    foreach ($attempt in 1..3) {
        $result = Invoke-Rclone @('link', $RemotePath)
        if ($result.Code -eq 0) {
            $candidate = Get-LastLine $result.Output
            if ($candidate.StartsWith('https://', [StringComparison]::Ordinal)) { return $candidate }
        }
        if ($attempt -lt 3) { Start-Sleep -Seconds 2 }
    }
    return ''
}

function Copy-ToClipboard([string[]]$Lines) {
    # Another program can hold the clipboard open for a moment.
    foreach ($attempt in 1..3) {
        try {
            Set-Clipboard -Value ($Lines -join "`r`n")
            return $true
        } catch {
            Start-Sleep -Milliseconds 200
        }
    }
    return $false
}

function Open-Url([string]$Url) {
    if (-not $Url.StartsWith('https://', [StringComparison]::Ordinal)) { return $false }
    try {
        Start-Process -FilePath $Url
        return $true
    } catch {
        return $false
    }
}

function Show-SingleLink([string]$Link, [string]$Label) {
    Write-Heading 'Share link'
    $copied = Copy-ToClipboard @($Link)
    Write-Text
    Write-Host 'Link:' -ForegroundColor White
    Write-Text "  $Link"
    Write-Text
    Write-Text "$Label on MEGA: $($script:Target)"
    Write-Text 'Anyone with the link can download it.'
    if ($copied) {
        Write-Text 'Link copied to the clipboard.'
    } else {
        Write-Text 'Could not copy the link automatically. Select it above.'
    }
    if (Confirm-Choice 'Open the link in your browser? (y/n) [n]:' $false) {
        if (Open-Url $Link) {
            Write-Text 'Opened in your browser.'
        } else {
            Write-Text 'Could not open a browser. Use the link above.'
        }
    }
    Exit-Wizard 0
}

# The \\?\ form lets Windows PowerShell read paths longer than 260 characters.
function Get-LongPath([string]$LocalPath) {
    if ($LocalPath -match '^[A-Za-z]:\\') { return "\\?\$LocalPath" }
    if ($LocalPath -match '^\\\\[^?.\\]') { return '\\?\UNC\' + $LocalPath.Substring(2) }
    return $LocalPath
}

function Test-LocalFile([string]$LocalPath) {
    return [IO.File]::Exists((Get-LongPath $LocalPath))
}

function Test-LocalFolder([string]$LocalPath) {
    return [IO.Directory]::Exists((Get-LongPath $LocalPath))
}

# Accepts what people paste or drag into the window. Returns nothing when the path cannot be used.
function Resolve-SourcePath([string]$Text) {
    $typed = $Text.Trim()
    if ($typed -match '^"(.*)"?$' -or $typed -match "^'(.*)'$") { $typed = $Matches[1] }
    $typed = $typed.Trim('"')
    if ($typed -eq '') { return $null }
    if ($typed -eq '~') {
        $typed = $env:USERPROFILE
    } elseif ($typed -match '^~[\\/](.*)$') {
        $typed = Join-Path $env:USERPROFILE $Matches[1]
    }
    try {
        $full = [IO.Path]::GetFullPath([IO.Path]::Combine((Get-Location -PSProvider FileSystem).ProviderPath, $typed))
    } catch {
        return $null
    }
    if ($full -ne [IO.Path]::GetPathRoot($full)) { $full = $full.TrimEnd('\', '/') }
    if ((Test-LocalFile $full) -or (Test-LocalFolder $full)) { return $full }
    return $null
}

# Returns nothing when no window can be shown, and an empty string when the window was cancelled.
function Show-Picker([string]$Kind) {
    if ($script:PipedInput -or [Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { return $null }
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $owner = New-Object Windows.Forms.Form
        $owner.TopMost = $true
        if ($Kind -eq 'file') {
            $dialog = New-Object Windows.Forms.OpenFileDialog
            $dialog.Title = 'Choose a file to upload'
            $dialog.InitialDirectory = $env:USERPROFILE
            $dialog.RestoreDirectory = $true
        } else {
            $dialog = New-Object Windows.Forms.FolderBrowserDialog
            $dialog.Description = 'Choose a folder to upload'
            $dialog.SelectedPath = $env:USERPROFILE
            $dialog.ShowNewFolderButton = $false
        }
        $result = $dialog.ShowDialog($owner)
        $owner.Dispose()
        if ($result -ne [Windows.Forms.DialogResult]::OK) { return '' }
        if ($Kind -eq 'file') { return $dialog.FileName }
        return $dialog.SelectedPath
    } catch {
        return $null
    }
}

function Select-Source([string]$Argument) {
    if ($Argument -ne '') {
        $script:Source = Resolve-SourcePath $Argument
        if (-not $script:Source) { Stop-WithError 'That path does not exist. Pass a file or folder to upload.' }
        $script:SourceKind = 'file'
        if (Test-LocalFolder $script:Source) { $script:SourceKind = 'folder' }
        return
    }

    Write-Heading 'What to upload'
    $script:SourceKind = ''
    while ($script:SourceKind -eq '') {
        $answer = (Read-Required 'File or folder? [f/d] [f]: ').ToLowerInvariant()
        if ($answer -in @('', 'f', 'file')) {
            $script:SourceKind = 'file'
        } elseif ($answer -in @('d', 'folder')) {
            $script:SourceKind = 'folder'
        } else {
            Write-Text 'Answer f or d.'
        }
    }

    $typed = Show-Picker $script:SourceKind
    if ($null -eq $typed) {
        $typed = Read-Required 'Path (you can drag it here): '
    } elseif ($typed -eq '') {
        Stop-Cancelled 'No source selected. Nothing was uploaded.'
    }
    $script:Source = Resolve-SourcePath $typed
    if (-not $script:Source) { Stop-WithError 'That path does not exist.' }
    if ($script:SourceKind -eq 'file' -and -not (Test-LocalFile $script:Source)) {
        Stop-WithError 'That path is not a regular file.'
    }
    if ($script:SourceKind -eq 'folder' -and -not (Test-LocalFolder $script:Source)) {
        Stop-WithError 'That path is not a folder.'
    }
}

# OneDrive placeholders are reparse points too, but they are real files and must be kept.
function Test-Link($Entry) {
    if (-not ($Entry.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $false }
    try {
        return ((Get-Item -LiteralPath $Entry.FullName -Force).LinkType -in @('SymbolicLink', 'Junction'))
    } catch {
        return $true
    }
}

function Get-FolderContents([string]$Folder) {
    $contents = [pscustomobject]@{
        Files      = New-Object Collections.Generic.List[string]
        Folders    = New-Object Collections.Generic.List[string]
        Unreadable = New-Object Collections.Generic.List[string]
        Links      = 0
        Bytes      = [long]0
    }
    $root = Get-LongPath $Folder
    $skip = Get-LongPath $script:CacheDir
    $waiting = New-Object Collections.Generic.Stack[string]
    $waiting.Push('')
    while ($waiting.Count -gt 0) {
        $rel = $waiting.Pop()
        $full = $root
        if ($rel -ne '') { $full = [IO.Path]::Combine($root, $rel) }
        try {
            $children = (New-Object IO.DirectoryInfo($full)).GetFileSystemInfos()
        } catch {
            $contents.Unreadable.Add($rel)
            continue
        }
        foreach ($child in $children) {
            $childRel = $child.Name
            if ($rel -ne '') { $childRel = [IO.Path]::Combine($rel, $child.Name) }
            if (Test-Link $child) {
                $contents.Links++
            } elseif ($child -is [IO.DirectoryInfo]) {
                if ($child.FullName -ne $skip) {
                    $contents.Folders.Add($childRel)
                    $waiting.Push($childRel)
                }
            } else {
                $contents.Files.Add($childRel)
                $contents.Bytes += $child.Length
            }
        }
    }
    return $contents
}

function Get-SourceName([string]$LocalPath) {
    $name = [IO.Path]::GetFileName($LocalPath)
    if ($name -eq '') { $name = $LocalPath.Substring(0, 1) }
    return $name
}

# Compress-Archive stops at 2 GB in Windows PowerShell, so the archive is streamed here.
function New-ZipArchive([string]$Folder, $Contents, [string]$ZipPath) {
    Add-Type -AssemblyName System.IO.Compression
    $root = Get-LongPath $Folder
    $top = Get-SourceName $Folder
    $separator = [IO.Path]::DirectorySeparatorChar
    $buffer = New-Object byte[] 1048576
    $oldest = New-Object DateTime(1980, 1, 1)
    $newest = New-Object DateTime(2107, 12, 31)
    $output = [IO.File]::Open($ZipPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite)
    try {
        $archive = New-Object IO.Compression.ZipArchive($output, [IO.Compression.ZipArchiveMode]::Create, $true)
        try {
            [void]$archive.CreateEntry("$top/")
            foreach ($rel in $Contents.Folders) {
                [void]$archive.CreateEntry("$top/" + $rel.Replace($separator, '/') + '/')
            }
            foreach ($rel in $Contents.Files) {
                $file = [IO.Path]::Combine($root, $rel)
                $share = [IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete
                $reader = [IO.File]::Open($file, [IO.FileMode]::Open, [IO.FileAccess]::Read, $share)
                try {
                    $entry = $archive.CreateEntry("$top/" + $rel.Replace($separator, '/'), [IO.Compression.CompressionLevel]::Fastest)
                    $time = [IO.File]::GetLastWriteTime($file)
                    if ($time -lt $oldest) { $time = $oldest }
                    if ($time -gt $newest) { $time = $newest }
                    $entry.LastWriteTime = New-Object DateTimeOffset($time)
                    $writer = $entry.Open()
                    try {
                        while (($read = $reader.Read($buffer, 0, $buffer.Length)) -gt 0) {
                            $writer.Write($buffer, 0, $read)
                        }
                    } finally {
                        $writer.Dispose()
                    }
                } finally {
                    $reader.Dispose()
                }
            }
        } finally {
            $archive.Dispose()
        }
    } finally {
        $output.Dispose()
    }
}

function Remove-TempDir {
    if ($script:TempDir -and [IO.Directory]::Exists($script:TempDir)) {
        try {
            [IO.Directory]::Delete($script:TempDir, $true)
        } catch {
            Write-Text "Could not remove the temporary folder: $($script:TempDir)"
        }
    }
    $script:TempDir = $null
}

# Closing the window skips the cleanup, so archives left by wizards that are gone are removed at the next start.
function Remove-StaleArchives {
    if (-not [IO.Directory]::Exists($script:CacheDir)) { return }
    foreach ($folder in [IO.Directory]::GetDirectories($script:CacheDir, 'mega-upload-*')) {
        if ([IO.Path]::GetFileName($folder) -match '^mega-upload-([0-9]+)-') {
            if (-not (Get-Process -Id ([int]$Matches[1]) -ErrorAction SilentlyContinue)) {
                try {
                    [IO.Directory]::Delete($folder, $true)
                } catch {
                    Write-Verbose "Still in use: $folder"
                }
            }
        }
    }
}

function New-TempDir {
    try {
        [void][IO.Directory]::CreateDirectory($script:CacheDir)
        $name = "mega-upload-$PID-" + [IO.Path]::GetRandomFileName()
        $script:TempDir = Join-Path $script:CacheDir $name
        [void][IO.Directory]::CreateDirectory($script:TempDir)
    } catch {
        Stop-WithError "Could not create the cache folder: $($script:CacheDir)"
    }
}

function Write-SummaryLine([string]$Label, [string]$Value) {
    Write-Text ('  {0,-12} {1}' -f $Label, $Value)
}

function Select-FolderMode {
    Write-Heading 'Folder handling'
    Write-Text 'rclone cannot create a working MEGA folder link, so option 3 uses MEGAcmd for it.'
    Write-Text 'How should the folder be uploaded?'
    Write-Text '  1. Zip the folder (one link, default)'
    Write-Text '  2. Upload the folder, one link per file'
    if ($script:MegaClient) {
        Write-Text '  3. Upload the folder, one link for the whole folder'
    } else {
        Write-Text '  3. Upload the folder only, then create the link in MEGA web (MEGAcmd is not installed)'
    }
    while ($true) {
        $answer = (Read-Required 'Choice [1]: ').ToLowerInvariant()
        if ($answer -in @('', '1', 'zip')) { return 'zip' }
        if ($answer -in @('2', 'raw', 'per-file')) { return 'raw' }
        if ($answer -in @('3', 'web')) { return 'web' }
        Write-Text 'Answer 1, 2, or 3.'
    }
}

function Select-Destination {
    Write-Heading 'Destination'
    $listing = Invoke-Rclone @('lsf', "$($script:Remote):", '--dirs-only')
    $folders = @(Split-Lines $listing.Output | ForEach-Object { Get-SafeText ($_ -replace '/$', '') })
    if ($folders.Count -gt 0) {
        $limit = [Math]::Min(8, $folders.Count)
        $line = 'Existing folders: ' + ($folders[0..($limit - 1)] -join ', ')
        if ($folders.Count -gt $limit) { $line += ", and $($folders.Count - $limit) more" }
        Write-Text $line
    }
    Write-Text 'Type a folder name or path, or leave blank for the MEGA root.'
    while ($true) {
        $rel = ConvertTo-RemotePath (Read-Required 'Destination folder (blank for MEGA root): ')
        if ($null -eq $rel) {
            Write-Text 'Use a path inside the MEGA remote.'
            continue
        }
        $script:DestRel = $rel
        $script:DestCreate = $false
        if (Test-RemoteFolder $rel) { return }
        Write-Text "Folder does not exist: $($script:Remote):$rel"
        if (Confirm-Choice 'Create it? (y/n) [y]:' $true) {
            $script:DestCreate = $true
            return
        }
    }
}

function Select-UploadName([bool]$AsFolder) {
    Write-Heading 'Name on MEGA'
    $default = Get-SourceName $script:Source
    if ($script:FolderMode -eq 'zip') { $default = "$default.zip" }
    $label = 'File name'
    if ($AsFolder) { $label = 'Folder name' }
    while ($true) {
        $answer = Read-Required "$label [$default]: "
        if ($answer -eq '') { $answer = $default }
        if ($answer -in @('.', '..') -or $answer -match '[\\/]') {
            Write-Text 'Use a name without slashes.'
            continue
        }
        $script:UploadName = $answer
        $script:Overwrite = $false
        $path = Join-RemotePath $script:DestRel $answer
        $script:Target = "$($script:Remote):$path"
        if (-not $script:DestCreate) {
            if ($AsFolder) {
                if (Test-RemoteFolder $path) {
                    Write-Text 'That folder already exists on MEGA.'
                    if (-not (Confirm-Choice 'Merge into it and overwrite changed files? (y/n) [n]:' $false)) { continue }
                    $script:Overwrite = $true
                }
            } elseif (Test-RemoteFile $script:DestRel $answer) {
                Write-Text 'That file already exists on MEGA.'
                if (-not (Confirm-Choice 'Overwrite it? (y/n) [n]:' $false)) { continue }
                $script:Overwrite = $true
            }
        }
        return
    }
}

function Show-Summary($Contents, [bool]$AsFolder) {
    Write-Heading 'Summary'
    Write-SummaryLine 'Source' $script:Source
    Write-SummaryLine 'Source size' (Get-BytesLabel $script:SourceBytes)
    if ($script:SourceKind -eq 'folder') {
        Write-SummaryLine 'Contents' "$($Contents.Files.Count) files"
        if ($Contents.Links -gt 0) {
            Write-SummaryLine 'Skipped' "$($Contents.Links) symbolic links or junctions"
        }
        $packaging = @{
            zip = 'one zip archive'
            raw = 'folder, one link per file'
            web = 'folder, one link for the whole folder'
        }
        Write-SummaryLine 'Packaging' $packaging[$script:FolderMode]
    }
    Write-SummaryLine 'Destination' $script:Target
    if ($script:FolderMode -eq 'raw') {
        Write-SummaryLine 'Visibility' 'public link per file (anyone with a link can download)'
    } elseif ($script:FolderMode -eq 'web') {
        Write-SummaryLine 'Visibility' 'public folder link (anyone with the link can download)'
    } else {
        Write-SummaryLine 'Visibility' 'public link (anyone with the link can download)'
    }
    if ($script:DestCreate) { Write-SummaryLine 'Folder' 'will be created' }
    if ($script:Overwrite) {
        if ($AsFolder) {
            Write-SummaryLine 'Existing' 'folder will be merged'
        } else {
            Write-SummaryLine 'Existing' 'file will be overwritten'
        }
    }
    if (Test-ExceedsFree $script:SourceBytes) {
        $size = Get-BytesLabel $script:SourceBytes
        $free = Get-BytesLabel $script:FreeBytes
        Write-Text
        if ($script:FolderMode -eq 'zip') {
            Write-Host "Note: this folder is $size but MEGA has only $free free." -ForegroundColor Yellow
            Write-Host 'The zip may be smaller, so the wizard will check the archive size before uploading.' -ForegroundColor Yellow
        } else {
            Write-Host "Note: this upload is $size but MEGA has only $free free." -ForegroundColor Yellow
            [void](Request-Space $script:SourceBytes)
        }
    }
}

function Compress-Source($Contents) {
    Write-Heading 'Packing folder'
    Write-Text 'Creating the zip archive. This can take a while for large folders.'
    if ($Contents.Unreadable.Count -gt 0) {
        Stop-WithError "Could not read this folder: $(Join-Path $script:Source $Contents.Unreadable[0])"
    }
    New-TempDir
    $zip = Join-Path $script:TempDir 'upload.zip'
    try {
        New-ZipArchive $script:Source $Contents $zip
    } catch {
        Stop-WithError "Could not create the zip archive. $($_.Exception.GetBaseException().Message)"
    }
    $bytes = (New-Object IO.FileInfo($zip)).Length
    $size = Get-BytesLabel $bytes
    Write-Text "Archive size: $size"
    if (Test-ExceedsFree $bytes) {
        Write-Text "The zip is $size but MEGA has only $(Get-BytesLabel $script:FreeBytes) free."
        if (-not (Request-Space $bytes)) {
            Stop-WithError "The zip is $size but MEGA has only $(Get-BytesLabel $script:FreeBytes) free. Free up space and try again."
        }
    }
    return $zip
}

function Complete-FolderLink([bool]$AutoLink, [string]$MegaPath) {
    Write-Heading 'Folder uploaded'
    Write-Text "The folder is at: $($script:Target)"
    if ($AutoLink) {
        Write-Text 'Creating the folder link.'
        if (New-MegaCmdFolderLink $MegaPath) { Show-SingleLink $script:FolderLink 'Folder' }
        Write-Text
        Write-Text 'Could not create the folder link automatically. The upload itself finished.'
    }

    $folderId = ''
    $listing = Invoke-Rclone @('lsf', "$($script:Remote):$($script:DestRel)", '--dirs-only', '--max-depth', '1', '--format', 'ip', '--separator', "`t")
    foreach ($line in @(Split-Lines $listing.Output)) {
        $fields = $line.Split([char]9)
        if ($fields.Count -ge 2 -and $fields[1] -ceq "$($script:UploadName)/") {
            $folderId = $fields[0]
            break
        }
    }

    Write-Text 'Open MEGA, use the Share or Link action on the folder, then copy the folder link.'
    if ($folderId -ne '') {
        $url = "https://mega.nz/fm/$folderId"
        if (Confirm-Choice 'Open the uploaded folder in MEGA web? (y/n) [y]:' $true) {
            if (Open-Url $url) {
                Write-Text 'Opened the folder in your browser.'
            } else {
                Write-Text "Could not open a browser. Open this after logging in: $url"
            }
        }
    } elseif (Confirm-Choice 'Open MEGA in your browser? (y/n) [y]:' $true) {
        if (Open-Url 'https://mega.nz/') {
            Write-Text 'Opened MEGA in your browser.'
        } else {
            Write-Text 'Could not open a browser. Go to https://mega.nz/ manually.'
        }
    }
    Exit-Wizard 0
}

function Complete-FileLinks {
    Write-Heading 'Share links'
    Write-Text 'Creating one link per file.'
    $files = @(Split-Lines (Invoke-Rclone @('lsf', $script:Target, '--files-only', '--recursive')).Output)
    if ($files.Count -eq 0) { Stop-WithError "Upload finished but no files were found at $($script:Target)." }

    $linkDir = Join-Path $script:DataDir 'links'
    $safeName = $script:UploadName -replace '[^A-Za-z0-9._-]', '-'
    if ($safeName.Length -gt 80) { $safeName = $safeName.Substring(0, 80) }
    $linkFile = Join-Path $linkDir "$(Get-Date -Format 'yyyyMMdd-HHmmss')-$safeName.txt"
    try {
        [void][IO.Directory]::CreateDirectory($linkDir)
        $header = "MEGA folder: $($script:Target)`r`nCreated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')`r`n`r`n"
        [IO.File]::WriteAllText($linkFile, $header, $script:Utf8)
    } catch {
        Stop-WithError "Could not create the link folder: $linkDir"
    }

    $links = New-Object Collections.Generic.List[string]
    $failures = 0
    for ($i = 0; $i -lt $files.Count; $i++) {
        Write-Text "  [$($i + 1)/$($files.Count)] $(Get-SafeText $files[$i])"
        $link = Get-ShareLink "$($script:Target)/$($files[$i])"
        if ($link -ne '') {
            $links.Add($link)
            Write-Text "      $link"
        } else {
            $failures++
            $link = 'FAILED'
            Write-Text '      link failed'
        }
        [IO.File]::AppendAllText($linkFile, "$($files[$i])`t$link`r`n", $script:Utf8)
    }

    Write-Text
    Write-Text "Links saved to: $linkFile"
    $copied = $false
    if ($links.Count -gt 0) { $copied = Copy-ToClipboard $links.ToArray() }

    if ($failures -gt 0) {
        Write-Text
        Write-Host "$failures of $($files.Count) links could not be created. The upload itself finished." -ForegroundColor Yellow
        Exit-Wizard 1
    }
    if ($copied) {
        Write-Text 'All links copied to the clipboard.'
    } else {
        Write-Text 'Could not copy the links automatically. They are listed above and saved to the file.'
    }
    if (Confirm-Choice 'Open the first file link in a browser? (y/n) [n]:' $false) {
        if (Open-Url $links[0]) {
            Write-Text 'Opened the first link in your browser.'
        } else {
            Write-Text 'Could not open a browser. Use a link above.'
        }
    }
    Exit-Wizard 0
}

function Start-Wizard([string]$Argument) {
    Write-Host 'MEGA Upload Wizard' -ForegroundColor White
    Write-Text 'Uploads one file or folder to MEGA with rclone, then gives you a share link.'
    Write-Text 'Nothing is uploaded until you confirm the summary.'

    $script:Rclone = Find-Rclone
    if (-not $script:Rclone) {
        Stop-WithError 'Required command not found: rclone. Install it with "winget install Rclone.Rclone", then start the wizard again.'
    }
    $script:MegaClient = Find-MegaClient
    Remove-StaleArchives

    Select-Remote
    $remote = $script:Remote
    Write-Text "Remote: ${remote}:"
    if (-not (Update-About $remote)) {
        Stop-WithError "Could not connect to ${remote}:. Run 'rclone config reconnect ${remote}:' and try again."
    }
    $script:FreeBytes = $script:AboutFree
    if ($null -ne $script:FreeBytes) {
        Write-Text "Connected. $(Get-BytesLabel $script:FreeBytes) free on MEGA."
    }

    if (Confirm-Choice "See what is saved on ${remote}: or delete things before uploading? (y/n) [n]:" $false) {
        Show-Drive $remote 'continue to the upload'
        if ($null -ne $script:AboutFree) {
            $script:FreeBytes = $script:AboutFree
            Write-Text "$(Get-BytesLabel $script:FreeBytes) free on MEGA."
        }
    }

    Select-Source $Argument
    $contents = $null
    if ($script:SourceKind -eq 'folder') {
        $contents = Get-FolderContents $script:Source
        if ($contents.Files.Count -eq 0) { Stop-WithError 'That folder contains no files.' }
        $script:SourceBytes = $contents.Bytes
        $script:FolderMode = Select-FolderMode
    } else {
        $script:SourceBytes = (New-Object IO.FileInfo((Get-LongPath $script:Source))).Length
    }
    $asFolder = $script:FolderMode -in @('raw', 'web')

    Select-Destination
    Select-UploadName $asFolder
    Show-Summary $contents $asFolder
    if (-not (Confirm-Choice 'Upload? (y/n) [y]:' $true)) {
        Stop-Cancelled 'Cancelled. Nothing was uploaded.'
    }

    # Log in before uploading so any question comes up while you are still here.
    $autoLink = $false
    $megaPath = '/' + (Join-RemotePath $script:DestRel $script:UploadName)
    if ($script:FolderMode -eq 'web' -and $script:MegaClient) {
        if ($megaPath -match '[*?"]') {
            Write-Text 'MEGAcmd cannot use a path with *, ? or a quote in it, so create this link in MEGA web.'
        } elseif (Use-MegaCmdAccount $remote) {
            $autoLink = $true
        } else {
            Write-Text 'MEGAcmd is not logged in to this account. After the upload, create the link in MEGA web.'
        }
    }

    Write-Heading 'Uploading'
    $options = @('--progress', '--stats', '2s', '--retries', '3', '--low-level-retries', '10')
    if ($autoLink -and $script:Overwrite) {
        # Files rclone adds to an already shared folder get no sharing key, so MEGAcmd merges.
        $code = Send-MegaCmdEntries $script:Source $megaPath
    } elseif ($asFolder) {
        $code = Invoke-Attached $script:Rclone (@('copy', $script:Source, $script:Target, '--create-empty-src-dirs') + $options)
    } else {
        $local = $script:Source
        if ($script:FolderMode -eq 'zip') { $local = Compress-Source $contents }
        $code = Invoke-Attached $script:Rclone (@('copyto', $local, $script:Target) + $options)
    }
    if ($code -ne 0) {
        Stop-WithError 'Upload did not finish. Check the output above. No share link was created.'
    }
    if ((Invoke-Rclone @('lsf', $script:Target, '--max-depth', '1')).Code -ne 0) {
        Stop-WithError "Upload finished but the item was not found at $($script:Target). No share link was created."
    }
    Remove-TempDir

    if ($script:FolderMode -eq 'web') { Complete-FolderLink $autoLink $megaPath }
    if ($script:FolderMode -eq 'raw') { Complete-FileLinks }

    $link = Get-ShareLink $script:Target
    if ($link -eq '') {
        Stop-WithError "Upload finished, but MEGA did not return a share link. The file is at $($script:Target)."
    }
    Show-SingleLink $link 'File'
}

$oldEncoding = [Console]::OutputEncoding
try {
    [Console]::OutputEncoding = $script:Utf8
    if ($script:PipedInput) {
        $script:InputReader = New-Object IO.StreamReader([Console]::OpenStandardInput(), $script:Utf8)
    } else {
        $Host.UI.RawUI.WindowTitle = 'MEGA Upload Wizard'
    }
    Start-Wizard $Path
} catch {
    Stop-WithError $_.Exception.GetBaseException().Message
} finally {
    Remove-TempDir
    [Console]::OutputEncoding = $oldEncoding
}
