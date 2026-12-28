# Checks for the parts that only the Windows version has. run.ps1 loads this file.
$file = Join-Path $ScriptDir 'mega-upload-wizard.ps1'
$tree = [Management.Automation.Language.Parser]::ParseFile($file, [ref]$null, [ref]$null)
$functions = $tree.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)
$text = ($functions | ForEach-Object { $_.Extent.Text }) -join "`n"
$wizard = New-Module -Name Wizard -ScriptBlock ([scriptblock]::Create($text))
& $wizard {
    $script:Utf8 = New-Object Text.UTF8Encoding($false)
    $script:CacheDir = 'none'
    $script:Remote = 'Mega'
}

New-Case 'sizes, selections and paths'
$sizes = @{
    0 = '0B'; 1023 = '1023B'; 1024 = '1.0KiB'; 1025 = '1.1KiB'; 10188 = '10KiB'; 10241 = '11KiB'
    1047553 = '1.0MiB'; 1048575 = '1.0MiB'; 9999999999 = '9.4GiB'; 21474836480 = '20GiB'
}
foreach ($size in $sizes.Keys) { Assert-Equal (& $wizard { Get-BytesLabel $args[0] } $size) $sizes[$size] "size $size" }
$selections = @{ '2 4-6' = '2 4 5 6'; '1,1,3' = '1 3'; '0' = ''; '5-7' = ''; '3-2' = ''; 'x' = ''; '99999999999999999999' = '' }
foreach ($selection in $selections.Keys) {
    Assert-Equal (@(& $wizard { Get-Selection 6 $args[0] } $selection) -join ' ') $selections[$selection] "selection $selection"
}
Assert-Equal (& $wizard { ConvertTo-RemotePath ' Mega:\a\\b/c/ ' }) 'a/b/c' 'backslashes in a destination'
Assert ($null -eq (& $wizard { ConvertTo-RemotePath 'a\..\b' })) 'refuses .. in a destination'
$tab = "`t"
$index = & $wizard { New-DriveIndex $args[0] } "5${tab}a/x.txt${tab}2026-01-02 10:00:00`n7${tab}a/X.txt${tab}2026-01-02 10:00:00`n-1${tab}A/${tab}2026-01-03 10:00:00`n1${tab}a/b/c.txt${tab}2026`nbroken`n"
Assert-Equal $index['a'].Size 13 'folder size'
Assert-Equal $index['a'].Files.Count 2 'names that differ only in case'
Assert-Equal $index['A'].Date '2026-01-03' 'folder names that differ only in case'

New-Case 'arguments reach other programs unchanged'
foreach ($value in 'a b', 'q"q', '\"', 'end\', 'two words\\', '\\srv\a b\', '%PATH% ^& |<>', "t`tab", '""', $password, "$accent$kanji") {
    $obscured = & $wizard { (Invoke-Captured -File $args[0] -Arguments @('obscure', '--', $args[1])).Output.Trim() } $Rclone $value
    $back = & $wizard { (Invoke-Captured -File $args[0] -Arguments @('reveal', '--', $args[1])).Output -replace '\r?\n\z', '' } $Rclone $obscured
    Assert-Equal $back $value 'argument'
}

New-Case 'a MEGAcmd server that keeps the pipes open'
$env:STANDIN_ROOT = $script:Root
$env:STANDIN_BACKGROUND = '1'
[IO.File]::WriteAllText((Join-Path $script:Root 'megacmd-user'), $email)
$clock = [Diagnostics.Stopwatch]::StartNew()
$user = & $wizard { $script:MegaClient = $args[0]; Get-MegaCmdUser } (Join-Path $megaDir 'MEGAclient.exe')
Assert-Equal $user $email 'signed-in user'
Assert ($clock.Elapsed.TotalSeconds -lt 6) 'did not wait for the server'
Remove-Item Env:STANDIN_ROOT, Env:STANDIN_BACKGROUND

if (-not $onWindows) { return }

New-Case 'a remote named like a drive'
[IO.File]::WriteAllText($script:Config, "[c]`ntype = mega`nuser = $email`npass = x`n")
$run = Invoke-Wizard @('1')
Assert ($run.Output.Contains("The remote 'c' is left out")) 'warns about the name'
Assert ($run.Output.Contains('No MEGA accounts are set up yet.')) 'does not offer it'

New-Case 'long paths and junctions'
Add-SavedAccount
$folder = Join-Path $script:Files 'deep'
$rel = (@('d' * 60) * 5) -join '\'
[void][IO.Directory]::CreateDirectory($folder)
& cmd.exe /d /c "mklink /J `"$folder\loop`" `"$folder`"" | Out-Null
$long = "\\?\$folder\$rel"
& $env:ComSpec /d /c "mkdir `"$long`"" 2>$null
if (-not [IO.Directory]::Exists($long)) { [void][IO.Directory]::CreateDirectory($long) }
[IO.File]::WriteAllText("$long\far.txt", 'far')
Assert (Test-Path -LiteralPath "$folder\loop") 'the junction exists'
$run = Invoke-Wizard @('1', 'n', '1', '', 'z.zip', 'y', 'n') $folder
Assert-Equal $run.Code 0 'exit code of the zip'
Assert ($run.Output.Contains('1 symbolic links or junctions')) 'says the junction is skipped'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $script:Drive 'z.zip'))
$entries = @($zip.Entries | Where-Object { $_.Length -gt 0 } | ForEach-Object { $_.FullName })
$zip.Dispose()
Assert-Equal ($entries -join '|') ('deep/' + $rel.Replace('\', '/') + '/far.txt') 'zip contents'
$run = Invoke-Wizard @('1', 'n', '2', '', 'raw', 'y', 'n') $folder
Assert-Equal $run.Code 0 'exit code of the separate files'
Assert ($run.Output.Contains('[1/1]')) 'uploads the file once'
& cmd.exe /d /c "rmdir `"$folder\loop`""

New-Case 'the .cmd launcher'
Add-SavedAccount
$file = Add-File $script:Files 'a & b (100%) ''c''.txt' 'x'
$info = New-Object Diagnostics.ProcessStartInfo((Join-Path $ScriptDir 'mega-upload-wizard.cmd'), "`"$file`"")
$info.UseShellExecute = $false
$info.RedirectStandardInput = $true
$info.RedirectStandardOutput = $true
$info.EnvironmentVariables['PATH'] = "$bin;$env:PATH"
$info.EnvironmentVariables['LOCALAPPDATA'] = $script:LocalData
$info.EnvironmentVariables['RCLONE_CONFIG'] = $script:Config
$info.EnvironmentVariables['STANDIN_RCLONE'] = $Rclone
$info.EnvironmentVariables['STANDIN_ROOT'] = $script:Root
$info.EnvironmentVariables['STANDIN_PASSWORD'] = $password
$info.EnvironmentVariables['STANDIN_TOTAL'] = '1000'
# Windows PowerShell must not load the modules of the PowerShell 7 that runs these tests.
$info.EnvironmentVariables.Remove('PSModulePath')
$process = [Diagnostics.Process]::Start($info)
$process.StandardInput.Write("1`nn`n`n`ny`nn`n")
$process.StandardInput.Close()
$output = $process.StandardOutput.ReadToEnd()
$process.WaitForExit()
$script:Last = [pscustomobject]@{ Output = $output }
Assert-Equal $process.ExitCode 0 'exit code'
Assert-Equal (Get-DriveFiles) 'a & b (100%) ''c''.txt' 'uploaded files'

New-Case 'typed into a real console window'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$driver = Join-Path $bin 'ConsoleDriver.exe'
& $compiler /nologo "/out:$driver" (Join-Path $standIns 'ConsoleDriver.cs') | Out-Host
$file = Add-File $script:Files "$accent.txt" 'x'
$steps = @(
    "Choose account [a]:`ta", "MEGA email:`t$email", "MEGA password:`t$password"
    "(y/n) [n]:`tn", "(blank for MEGA root):`tT$accent", "[y]:`t", "File name [$accent.txt]:`tn$accent.txt", "Upload? (y/n) [y]:`ty"
    "(y/n) [n]:`tn", "Press Enter to close...`t"
)
$stepsFile = Join-Path $script:Home_ 'steps.txt'
$screenFile = Join-Path $script:Home_ 'screen.txt'
[IO.File]::WriteAllLines($stepsFile, $steps, $utf8)
$shell = (Get-Process -Id $PID).Path
$command = "-NoProfile -ExecutionPolicy Bypass -File \`"$(Join-Path $ScriptDir 'mega-upload-wizard.ps1')\`" \`"$file\`""
$info = New-Object Diagnostics.ProcessStartInfo($driver, "`"$stepsFile`" `"$screenFile`" `"$shell`" `"$command`"")
$info.UseShellExecute = $false
$info.EnvironmentVariables['PATH'] = "$bin;$env:PATH"
$info.EnvironmentVariables['LOCALAPPDATA'] = $script:LocalData
$info.EnvironmentVariables['RCLONE_CONFIG'] = $script:Config
$info.EnvironmentVariables['STANDIN_RCLONE'] = $Rclone
$info.EnvironmentVariables['STANDIN_ROOT'] = $script:Root
$info.EnvironmentVariables['STANDIN_PASSWORD'] = $password
$info.EnvironmentVariables['STANDIN_TOTAL'] = '1000'
$process = [Diagnostics.Process]::Start($info)
$process.WaitForExit()
$screen = ''
if (Test-Path -LiteralPath $screenFile) { $screen = [IO.File]::ReadAllText($screenFile) }
$script:Last = [pscustomobject]@{ Output = $screen }
Assert-Equal $process.ExitCode 0 'exit code'
Assert ($screen.Contains('MEGA password: ***')) 'hides the password while you type'
Assert (-not $screen.Contains('%PATH%')) 'never shows the password'
Assert-Equal (Get-DriveFiles) "T$accent/n$accent.txt" 'uploaded files'

if (-not $Full) { return }

New-Case 'install and uninstall'
$programs = [Environment]::GetFolderPath('Programs')
$shortcut = Join-Path $programs 'MEGA Upload Wizard.lnk'
$appData = Join-Path $script:Home_ "Zo$accent $kanji"
[void][IO.Directory]::CreateDirectory($appData)
$oldAppData = $env:LOCALAPPDATA
$env:LOCALAPPDATA = $appData
$answer = 'n' | & (Join-Path $ScriptDir 'install.cmd')
Assert-Equal $LASTEXITCODE 0 'exit code of the install'
Write-Host $answer
$app = Join-Path $appData 'Programs\MEGA Upload Wizard'
foreach ($name in 'mega-upload-wizard.ps1', 'mega-upload-wizard.cmd', 'mega-upload-wizard.ico') {
    Assert (Test-Path -LiteralPath (Join-Path $app $name) -PathType Leaf) "installs $name"
}
$shellApp = New-Object -ComObject Shell.Application
$link = $shellApp.Namespace($programs).ParseName('MEGA Upload Wizard.lnk').GetLink
Assert ($link.Arguments.Contains((Join-Path $app 'mega-upload-wizard.ps1'))) "shortcut arguments: $($link.Arguments)"
Assert ($link.Path.EndsWith('powershell.exe', 'OrdinalIgnoreCase')) "shortcut target: $($link.Path)"
$icon = ''
[void]$link.GetIconLocation([ref]$icon)
Assert-Equal $icon (Join-Path $app 'mega-upload-wizard.ico') 'shortcut icon'
$answer = 'n' | & (Join-Path $ScriptDir 'install.cmd') -Uninstall
Assert-Equal $LASTEXITCODE 0 'exit code of the uninstall'
Assert (-not (Test-Path -LiteralPath $app)) 'removes the program folder'
Assert (-not (Test-Path -LiteralPath $shortcut)) 'removes the shortcut'
$env:LOCALAPPDATA = $oldAppData

New-Case 'zip larger than 4 GB'
$folder = Join-Path $script:Files 'large'
[void][IO.Directory]::CreateDirectory($folder)
$stream = [IO.File]::Create((Join-Path $folder 'big.bin'))
$stream.SetLength(4400000000)
$stream.Dispose()
$zip = Join-Path $script:Home_ 'large.zip'
& $wizard { New-ZipArchive $args[0] (Get-FolderContents $args[0]) $args[1] } $folder $zip
& 7z t $zip | Select-Object -Last 5 | Out-Host
Assert-Equal $LASTEXITCODE 0 '7-Zip accepts the archive'
