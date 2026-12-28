<p align="center">
  <img src="assets/mega-upload-wizard-256.png?v=1" width="112" alt="MEGA Upload Wizard icon">
</p>

<h1 align="center">MEGA Upload Wizard</h1>

<p align="center">
  Upload a file or folder to MEGA from the terminal and get a share link on
  your clipboard. You can also browse the drive and delete old files to make
  room. It is a fish script on Linux and a PowerShell script on Windows.
</p>

<p align="center">
  <img alt="Fish 3.4+" src="https://emblem.xdan.cc/badge.svg?label=fish&amp;message=3.4%2B&amp;look=connected&amp;labelColor=%233D3D3D&amp;color=%23C8323C&amp;icon=simple-icons:fishshell">
  <img alt="PowerShell 5.1+" src="https://emblem.xdan.cc/badge.svg?label=powershell&amp;message=5.1%2B&amp;look=connected&amp;labelColor=%233D3D3D&amp;color=%23C8323C&amp;icon=material-symbols:terminal">
  <img alt="Platform: Linux | Windows" src="https://emblem.xdan.cc/badge.svg?label=platform&amp;message=Linux%20%7C%20Windows&amp;look=connected&amp;labelColor=%233D3D3D&amp;color=%23C8323C&amp;icon=linux">
  <img alt="License: MIT" src="https://emblem.xdan.cc/badge.svg?label=license&amp;message=MIT&amp;look=connected&amp;labelColor=%233D3D3D&amp;color=%23C8323C&amp;icon=material-symbols:license">
</p>

<p align="center">
  <img src="docs/upload.png?v=1" alt="The upload steps, ending in a summary to confirm before anything is sent" width="49%">
  <img src="docs/drive.png?v=1" alt="The drive browser, listing folders and files with their sizes" width="49%">
</p>

---

The screenshots use a test account with made-up files. They show the Linux
version. The Windows version asks the same questions.

## Features

- Uploads one file or folder at a time and copies the share link to the clipboard.
- Uploads a folder as a zip with one link, as separate files with a link each, or
  as a folder with one link for all of it.
- Shows a summary first. Nothing is uploaded until you confirm it.
- Compares the upload with your free space, and opens the drive browser if it
  does not fit.
- Browses the drive with folder sizes, deletes several items at once
  (`d 2 4-6`), and empties the rubbish bin.
- Works with more than one MEGA account. You can add accounts and log out of
  them in the wizard.
- Asks before it overwrites a file or merges into a folder that already exists.

## Requirements

### Linux

- [fish](https://fishshell.com) 3.4 or newer
- [rclone](https://rclone.org) with MEGA support. The 1.53 and 1.60 packages in
  Debian and Ubuntu are built without it. If `rclone help backends` does not list
  `mega`, install rclone from its website.
- Konsole, for the app menu entry
- Optional:
  - `zip`, to upload folders as an archive
  - [MEGAcmd](https://mega.io/cmd), to create one link for a whole folder.
    Without it, the wizard uploads the folder and opens MEGA in your browser so
    you can make the link there.
  - `kdialog`, for a file picker. Without it you type or drag in the path.
  - `wl-clipboard` or `xclip`, to copy links

On Arch: `sudo pacman -S fish rclone zip kdialog wl-clipboard`

### Windows

- Windows PowerShell 5.1, which comes with Windows 10 and 11, or PowerShell 7
- [rclone](https://rclone.org): `winget install Rclone.Rclone`
- Optional: [MEGAcmd](https://mega.io/cmd), for the same reason as on Linux

The file picker, zip archives and clipboard use what Windows already has.

## Install

Download the archive for your system from the [latest release](https://github.com/AquaDanCookie/MEGA-Upload-Wizard/releases/latest).

### Linux

```bash
tar xzf MEGA-Upload-Wizard-v1.1.0-linux.tar.gz
cd MEGA-Upload-Wizard-v1.1.0-linux
./install.sh
```

This copies the script to `~/.local/bin/mega-upload-wizard.fish` and adds **MEGA
Upload Wizard** to the app menu. It does not need root. Run `./install.sh
--uninstall` to remove it.

### Windows

1. Right-click `MEGA-Upload-Wizard-v1.1.0-windows.zip` and choose **Extract All**.
2. Open the extracted folder and double-click `install.cmd`. The scripts are not
   signed, so Windows may ask whether you want to run it.

This copies the script to `%LOCALAPPDATA%\Programs\MEGA Upload Wizard` and adds
**MEGA Upload Wizard** to the Start menu. It does not need administrator rights.
To remove it, run `.\install.cmd -Uninstall` in a terminal in the extracted
folder.

You can also skip the install and double-click `mega-upload-wizard.cmd`.

## Usage

Start it from the app menu or Start menu, or pass a path to skip the file picker.

On Linux:

```bash
mega-upload-wizard.fish ~/Videos/clip.mp4
```

On Windows, in PowerShell:

```powershell
& "$env:LOCALAPPDATA\Programs\MEGA Upload Wizard\mega-upload-wizard.cmd" "$HOME\Videos\clip.mp4"
```

The first time, choose `a` to add a MEGA account. rclone remotes of type `mega`
that you already have show up in the list.

When you upload a folder as separate files, the links are also saved to a text
file in `~/.local/share/mega-upload-wizard/links`, or
`%LOCALAPPDATA%\mega-upload-wizard\links` on Windows.

## Your account and links

- Anyone with a share link can download the file.
- Your MEGA login is stored by rclone in its config file. rclone obscures the
  password but does not encrypt it, so treat that file as private. On Windows it
  is normally `%APPDATA%\rclone\rclone.conf`.
- Logging out removes the password from the rclone config, but the backup made
  beside it (`rclone.conf.bak-<date>`) still has it. Delete the backup once you
  no longer need it.
- While you log in, the password is passed to rclone or MEGAcmd as a command
  argument. On Linux, other users on the same computer could see it in the
  process list during that moment. On Windows, administrators and programs
  running under your own account could.
- MEGAcmd has its own login. The wizard asks before switching it to another
  account, because switching removes any MEGAcmd syncs.

## Known limitations

- There is no prompt for two-factor codes.
- One file or folder per run.
- Uploads to the real MEGA service have not been tested on Windows. The Windows
  version is tested in GitHub's Windows runner with the real rclone, but with a
  local folder in place of MEGA and a stand-in for MEGAcmd.
- On Windows, symbolic links and junctions inside a folder are skipped. The
  summary says how many.
- On Windows, rclone reads a one-letter name such as `c:` as a drive, so the
  wizard leaves out MEGA remotes with a one-letter name.

## Tests

`tests/run.ps1` runs a wizard from start to finish against a local folder. It
never uses your rclone config or a MEGA account. On both systems it needs rclone,
and on Linux it also needs PowerShell 7, fish and zip. The Windows tests replace
what is on your clipboard.

```bash
pwsh tests/run.ps1 -Target fish
```

```powershell
powershell -ExecutionPolicy Bypass -File tests\run.ps1
```

This project is not affiliated with MEGA.

## License

[MIT](LICENSE)
