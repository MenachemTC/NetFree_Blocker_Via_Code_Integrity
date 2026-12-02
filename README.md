# NetFree WiFree3 Code Integrity Lab

A focused, reversible WPF/App Control lab for blocking the exact current hashes of:

- the `tsh3` kernel driver, pinned to SHA-256 `DFADAB000400EF7F992B9316C05AF598E759D6A4231ECE60C4CD4437D56B8C15`
- `C:\Program Files\NetFree\WiFree3\service-wifree3.bin`
- `C:\Program Files\NetFree\WiFree3\ui-wifree3.exe`

Version 1.0.0 incorporates the tested Techloq workflow improvements: staged progress logs, exact PolicyId state, Code Integrity event 3099 / Status 0x0 deployment confirmation, non-modal UI results, duplicate-deployment protection, exact-policy removal, post-reboot block verification, recovery-reboot tracking, and recovery verification.

The tool does not delete or modify NetFree files, services, registry values, certificates, or ACLs. The user-mode hashes are captured from the current files at policy-build time; the driver hash is safety-pinned and the build stops if it changes.

Version 1.0.1 is the refreshed complete package after the initial live test succeeded. It retains exact-hash deployment, event 3099 confirmation, post-reboot verification, exact-policy recovery, parser validation, and the automatic GitHub Actions Windows build.
