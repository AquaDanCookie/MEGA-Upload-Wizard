# Changelog

## [1.1.0] (2026-12-28)

### Added

- A Windows version with the same steps as the Linux one. It is a PowerShell
  script that runs in the Windows PowerShell 5.1 that comes with Windows and in
  PowerShell 7. `install.cmd` adds it to the Start menu. It was tested in
  GitHub's Windows runner with a stand-in for MEGA, not with a real MEGA account.
- Automated tests that run both versions through the same uploads and deletes.

### Changed

- The Linux archive is now called `MEGA-Upload-Wizard-v1.1.0-linux.tar.gz`, and
  the folder inside it has the same name.

### Fixed

- Adding an account no longer fails when the password is a long run of letters
  and digits that rclone takes for an already obscured one.
- An account is no longer shown as logged out when its saved password happens to
  start with a dash in the rclone config.
- Logging in again now works with a password that starts with a dash.

## [1.0.0] (2026-12-28)

### Added

- Uploads a file, or a folder as a zip, as separate files, or as one shared
  folder, and copies the share link to the clipboard.
- Shows a summary and waits for your confirmation before it uploads.
- Browses the drive, deletes several items at once and empties the rubbish bin
  when you need room.
- Works with more than one MEGA account.
