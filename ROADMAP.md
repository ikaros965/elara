# Roadmap

## Now (v0.1 → v0.2)
- [ ] **Test the install guide from scratch** on a second Mac and fix every gap.
- [ ] A `doctor` script that runs the health check and prints one line per item.
- [ ] Offsite copy of the encrypted backups (the author uses an iCloud Drive folder with upload proof; not
      included yet because it depends on a small Swift helper).
- [ ] Memory safety net: snapshot the assistant's memory files into a git repo it can't reach, and alert when a
      file shrinks sharply (the author runs this; not included yet).
- [ ] Optional local OCR for scanned PDFs (ocrmypdf + tesseract).

## Later
- [ ] Support a paid primary model with better privacy terms, as a documented option.
- [ ] Intel Mac / other hypervisors: out of scope unless someone maintains it.
- [ ] Run the generic scripts on a real Mac and VM, and record the results in each script header.
- [ ] Stub tests for the parts of the guest scripts that `tests/guest-rollback-test.sh` doesn't cover (the update's
      final checks, the AppArmor and zram success paths).
- [ ] Support `lume run --vnc disabled` (Lume 0.6.0+) in the watchdog through a setting, and test it.

## Good first issues
- [ ] shellcheck SC2034/SC2120 warnings in `elara-update.sh`, `elara-update-guest.sh`, `harden-lock-workspace.sh`.
- [ ] `install-launchd.sh --uninstall`.
- [ ] Turn the illustrative `templates/openclaw.example.json5` into a checked patch file, validated with
      `openclaw config patch --dry-run` in a container.
- [ ] Translate docs/install.md into another language.
- [ ] A diagram (SVG) of docs/architecture.md.
