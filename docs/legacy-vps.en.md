[Русский](legacy-vps.md) · **English** · [Back to README](../README.en.md)

# Migrating an existing VPS service

Starting with 1.10.0, new installations carry the `antigravity-proxy-v2` marker and a `manifest.sha256` file. The hashes help detect changed files during reinstallation and removal. A root administrator can replace both the files and the manifest.

For an `antigravity-proxy-v1` installation, the wizard can retrieve a running service’s profile again if the port, configuration, unit hash and, for Hysteria, certificate fingerprint match. The original hashes of the binary and keys are unknown. The wizard cannot start a stopped v1 service, remove it or change the settings of a running process. **Legacy Hysteria services may still check for updates.**

If a legacy removal stopped midway and left `.removal`, keep the marker and skip migration. Back up the remaining files and unit in a root-only location. An administrator must inspect the service and restore a consistent v1 backup before migrating. Rotate any credentials that may have been readable by other users.

## Ubuntu administrator procedure

Run these commands in Bash as root during a scheduled maintenance window. The example uses Hysteria on port 24443. For Shadowsocks, use `kind=shadowsocks` and your actual port. Copy the reviewed `Resources/setup-vps-proxy.sh` from version 1.10.0 to a directory accessible only to root and change into that directory. Prevent concurrent changes to the service throughout the review.

```bash
kind=hysteria
port=24443
root=/opt/antigravity-proxy-$kind
unit=antigravity-proxy-$kind.service
unit_file=/etc/systemd/system/$unit
cat "$root/owner"
ls -la "$root"
systemctl cat "$unit"
sha256sum "$unit_file"
cat "$root/unit.sha256"
```

1. Verify the v1 marker, protocol, port, unit path and both SHA-256 values. Stop if you find `.removal`, an existing manifest, symlinks in place of files, extra systemd overrides or unexpected changes. Make a secure backup of the service directory and unit outside the service directory.
2. Compare the configuration, secret, keys and binary against a trusted copy. To check the binary, use the release for the server architecture and the SHA-256 digest in the setup script. For Shadowsocks, verify the archive digest first, then compare the extracted `ssserver` with `$root/proxy`. If you cannot establish the files’ origin, stop here.
3. **Hysteria only.** Add `Environment=HYSTERIA_DISABLE_UPDATE_CHECK=true` to the `[Service]` section of `$unit_file`. Review the diff against the backup. Update the hash and reload the unit using the commands below. Restarting a running service briefly interrupts connections.

```bash
sha256sum "$unit_file" > "$root/unit.sha256" &&
    systemctl daemon-reload &&
    systemctl try-restart "$unit" &&
    systemctl show "$unit" --property=Environment --property=ActiveState
```

Verify that systemd reports the expected environment variable and service state. On failure, restore the original unit and its hash from backup, reload systemd configuration and check the service.

4. **Both protocols.** Explicitly adopt the files you have verified.

```bash
bash ./setup-vps-proxy.sh "$kind" "$port" --adopt-reviewed-v1
```

On success, the command prints `Migration complete. Service state unchanged.`, sets the v2 marker and saves the manifest. Service state and connection details stay unchanged. If interrupted after the marker is written but before the manifest is complete, restore the verified v1 marker from backup and move the incomplete manifest outside the directory before repeating the review. After migration, use the 1.10.0 wizard.
