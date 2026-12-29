# Disaster Recovery

Restore the homelab on a new Raspberry Pi / Debian / Ubuntu host after a disk failure, a broken OS,
accidental deletion or a hardware replacement.

## What you need

| Item | Where it is |
|---|---|
| Compose files, scripts, config, docs | this Git repository |
| Service data | local backup `~/homelab/backups/<date>/` **or** the offsite restic repository on the VPS |
| `.env` (secrets) | inside every backup (`env`, mode 600) and in your password manager |
| restic password (`BACKREST_RESTIC_PASSWORD`) | **password manager** — without it the offsite copy is unreadable |
| Admin access to the VPS | your own SSH key (to authorise the new Pi's key) |
| `config/pihole-custom-dns.list` | backup of the repo directory, or recreate from the `.example` |

## Recovery time

| Scenario | Estimated time |
|---|---|
| Restore data from a local backup on the same Pi | 5–10 min |
| New OS on the same disk, local backup survived | ~30 min |
| New disk / new Pi, data from the VPS | ~1 hour |

---

## 1. Operating system and Docker

Install Raspberry Pi OS Lite (64-bit) or Debian / Ubuntu Server, then:

```bash
sudo apt update && sudo apt upgrade -y
git clone git@github.com:YOUR_USER/homelab.git ~/homelab && cd ~/homelab
sudo ./provision.sh            # Docker, daemon config, swap, SSH hardening, packages
```

Or from a laptop: `make ansible-provision` (see [`ansible/README.md`](../ansible/README.md)).
Log out and in again so the docker group applies.

## 2. Get the backup

**Local backup still there** — skip to step 3.

**From the VPS (offsite):**

1. Create an SSH key for Backrest on the new Pi and authorise it on the VPS (you log in as admin there):
   ```bash
   mkdir -p ~/homelab/data/backrest/ssh && cd ~/homelab/data/backrest/ssh
   ssh-keygen -q -t ed25519 -N "" -C backrest@rpi -f id_ed25519
   cat id_ed25519.pub     # add as "restrict <key>" to /home/backup-rpi/.ssh/authorized_keys on the VPS
   sed 's/HostName vps.example.com/HostName <VPS-IP>/' ~/homelab/config/backrest/ssh_config.example > config
   ssh-keyscan -t ed25519 <VPS-IP> > known_hosts
   ```
2. Restore the latest snapshot with restic (any machine with restic and that key works):
   ```bash
   sudo apt install -y restic
   export RESTIC_PASSWORD='…'                    # from the password manager
   restic -r sftp:backup-rpi@<VPS-IP>:/restic \
     -o sftp.args="-i $HOME/homelab/data/backrest/ssh/id_ed25519 -o IPQoS=none" snapshots
   restic -r sftp:backup-rpi@<VPS-IP>:/restic \
     -o sftp.args="-i $HOME/homelab/data/backrest/ssh/id_ed25519 -o IPQoS=none" \
     restore latest --target /tmp/restore
   mkdir -p ~/homelab/backups && cp -a /tmp/restore/source/backups/current ~/homelab/backups/from-vps
   ```
   (Or start Backrest first — `make start` — add the repository in its UI and use *Restore*.)

### Offsite history on the VPS

The Pi's SFTP account can delete the live restic repository, so the VPS keeps its own dated,
root-only copies outside the chroot: `/srv/backup-snapshots/rpi/<date>/` (daily 06:00 UTC, 30 days;
`deploy/vps/` in this repository — script, service and timer). If the live repository was wiped:

```bash
ssh <admin>@<vps>
sudo ls /srv/backup-snapshots/rpi/
sudo rsync -a /srv/backup-snapshots/rpi/<date>/ /srv/sftp/backup-rpi/restic/
sudo chown -R backup-rpi:backup-rpi /srv/sftp/backup-rpi/restic
```

Install on a new VPS: copy `deploy/vps/backup-rpi-snapshot.sh` to `/usr/local/sbin/backup-rpi-snapshot`
(root, 750), the `.service` and `.timer` to `/etc/systemd/system/`, then
`systemctl enable --now backup-rpi-snapshot.timer`.

### Rotating the restic password

```bash
docker exec -e RESTIC_PASSWORD=<old> backrest restic -r sftp:ovh-backup:/restic key add   # new password
# Backrest UI → repository → password; .env → BACKREST_RESTIC_PASSWORD; password manager
docker exec -e RESTIC_PASSWORD=<new> backrest restic -r sftp:ovh-backup:/restic key list
docker exec -e RESTIC_PASSWORD=<new> backrest restic -r sftp:ovh-backup:/restic key remove <old-id>
```

## 3. Secrets

```bash
cd ~/homelab
cp backups/<name>/env .env && chmod 600 .env     # or: cp .env.example .env and fill it in
cp config/pihole-custom-dns.list.example config/pihole-custom-dns.list   # if not restored
```

## 4. Restore data and start

```bash
scripts/restore.sh        # choose the backup; verifies checksums and archives
```

`restore.sh` stops the services, restores every archive into `data/`, starts the stack, imports
the Pi-hole Teleporter export and rebuilds gravity.

## 5. Monitoring, backups, cron

```bash
make install-agent        # homelab-agent (sudo)
make install              # backups, updates, logrotate
```

Other scheduled jobs are in `backups/<name>/crontab`; add back the ones you need with `crontab -e`.

- **Backrest** — if `data/backrest/config` was restored, the repository and plan are back; check the UI (:9898)
  and that `data/backrest/ssh/config` points to the VPS.
- **Beszel** — if the hub was restored, nothing to do; otherwise add the system again and update `BESZEL_AGENT_KEY`.
- **Uptime Kuma** — the push monitor URL goes back into `/etc/homelab-agent/config.yaml` (`heartbeat.url`).

## 6. Tailscale

The restored state usually logs the node back in. If not (new hardware, deleted node):
```bash
cd ~/homelab/compose/tailscale
TS_AUTHKEY= docker compose --env-file ../../.env --env-file ../../versions.env up -d --force-recreate
docker logs tailscale 2>&1 | grep login.tailscale.com     # open the link
```
Then approve the subnet routes, disable key expiry, and check the tailnet DNS points to the node's new IP.

## 7. Verify

```bash
make agent-status                          # all checks OK
dig google.com @127.0.0.1                  # Pi-hole
dig google.com @127.0.0.1 -p 5335          # Unbound
dig status.example.com @127.0.0.1          # local record → 192.168.0.101
curl -Ik https://status.example.com        # HTTPS through NPM
```

Omada: log in at `https://<pi>:8043` and check that the access points are *Connected*.

---

## Testing recovery

A backup that was never restored is a hope, not a backup. Once a quarter:

1. In Backrest, restore one file from the latest snapshot to `/tmp` and open it.
2. Check `checksums.sha256` of a local backup: `cd backups/current && sha256sum -c checksums.sha256`.
3. Once a year: full restore on a spare SD card / disk.

## Common problems

| Problem | Fix |
|---|---|
| A name resolves to a public IP instead of `192.168.0.101` | the device is not using Pi-hole: flush its DNS cache, renew the DHCP lease |
| Services down after a reboot | `docker ps -a`, then `make start` |
| Certificates missing in NPM | restore `nginx-letsencrypt.tar.gz` or re-issue in the NPM UI (DNS-01) |
| Tailscale restarting in a loop | expired key — see step 6; `TS_AUTH_ONCE=true` prevents the loop |
| SSH / SFTP to the VPS hangs | `IPQoS none` missing in the SSH config |
| Pi-hole has no blocklists after restore | `docker exec pihole pihole -g` |
