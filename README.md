<p align="center">
  <img src="assets/mega-upload-wizard-256.png?v=1" width="112" alt="MEGA Upload Wizard icon">
</p>

<h1 align="center">MEGA Upload Wizard</h1>

<p align="center">
  Upload a file or folder to MEGA from the terminal and get a share link on
  your clipboard. You can also browse the drive and delete old files to make
  room.
</p>

<p align="center">
  <img alt="Fish 3.4+" src="https://emblem.xdan.cc/badge.svg?label=fish&amp;message=3.4%2B&amp;look=connected&amp;labelColor=%233D3D3D&amp;color=%23C8323C&amp;icon=simple-icons:fishshell">
  <img alt="Platform: Linux" src="https://emblem.xdan.cc/badge.svg?label=platform&amp;message=Linux&amp;look=connected&amp;labelColor=%233D3D3D&amp;color=%23C8323C&amp;icon=linux">
  <img alt="License: MIT" src="https://emblem.xdan.cc/badge.svg?label=license&amp;message=MIT&amp;look=connected&amp;labelColor=%233D3D3D&amp;color=%23C8323C&amp;icon=material-symbols:license">
</p>

<p align="center">
  <img src="docs/upload.png?v=1" alt="The upload steps, ending in a summary to confirm before anything is sent" width="49%">
  <img src="docs/drive.png?v=1" alt="The drive browser, listing folders and files with their sizes" width="49%">
</p>

---

The screenshots use a test account with made-up files.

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

- [fish](https://fishshell.com) 3.4 or newer
- [rclone](https://rclone.org)
- Konsole, for the app menu entry
- Optional:
  - `zip`, to upload folders as an archive
  - [MEGAcmd](https://mega.io/cmd), to create one link for a whole folder.
    Without it, the wizard uploads the folder and opens MEGA in your browser so
    you can make the link there.
  - `kdialog`, for a file picker. Without it you type or drag in the path.
  - `wl-clipboard` or `xclip`, to copy links

On Arch: `sudo pacman -S fish rclone zip kdialog wl-clipboard`

## Install

Download the archive from the [latest release](https://github.com/AquaDanCookie/MEGA-Upload-Wizard/releases/latest), then:

```bash
tar xzf MEGA-Upload-Wizard-v1.0.0.tar.gz
cd MEGA-Upload-Wizard-v1.0.0
./install.sh
```

This copies the script to `~/.local/bin/mega-upload-wizard.fish` and adds **MEGA
Upload Wizard** to the app menu. It does not need root. Run `./install.sh
--uninstall` to remove it.

## Usage

Start it from the app menu, or pass a path to skip the file picker:

```bash
mega-upload-wizard.fish ~/Videos/clip.mp4
```

The first time, choose `a` to add a MEGA account. rclone remotes of type `mega`
that you already have show up in the list.

When you upload a folder as separate files, the links are also saved to a text
file in `~/.local/share/mega-upload-wizard/links`.

## Your account and links

- Anyone with a share link can download the file.
- Your MEGA login is stored by rclone in its config file. rclone obscures the
  password but does not encrypt it, so treat that file as private.
- Logging out removes the password from the rclone config, but the backup made
  beside it (`rclone.conf.bak-<date>`) still has it. Delete the backup once you
  no longer need it.
- While you log in, the password is passed to rclone or MEGAcmd as a command
  argument. Other users on the same computer could see it in the process list
  during that moment.
- MEGAcmd has its own login. The wizard asks before switching it to another
  account, because switching removes any MEGAcmd syncs.

## Known limitations

- There is no prompt for two-factor codes.
- One file or folder per run.

This project is not affiliated with MEGA.

## License

[MIT](LICENSE)
