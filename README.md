# Seepark Vösendorf Nord II · Gästeparkplatzfinder installer

One command in a Debian 12/13 LXC container or Debian/Ubuntu server:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/guestparking-install/main/install.sh)"
```

The installer downloads the application from the private source repository
`acdcnow/guestparking-web`, installs Node.js and Caddy, creates the service
account and private data directories, configures the systemd service and HTTPS
virtual host, enables firewall ports when UFW is active, and runs a health check.

## Requirements

| Item | Requirement |
| --- | --- |
| System | Debian 12/13 or Ubuntu, x86_64 or arm64 |
| Init | `systemd` as PID 1 |
| Rights | `root` inside the container/server |
| Network | Internet access to Debian/NodeSource/Caddy/GitHub |
| Disk | About 500 MB free in `/opt` and `/var` |
| Ports | 80 and 443 free for Caddy; local LXC mode needs 443 |
| Address | A public DNS name, or `--local` for the LXC LAN IPv4 address |
| SMTP | An SMTP account for password and booking emails |

Check the system first without changing anything:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/guestparking-install/main/install.sh)" --probe
```

## Private source token

The application repository is private. The installer asks once for a GitHub
fine-grained token and checks access before downloading. The token is only used
for the download and is never stored.

Create it once:

1. Open <https://github.com/settings/personal-access-tokens> → **Fine-grained tokens**.
2. Name it, for example, `guestparking-installer`.
3. **Repository access** → **Only select repositories** → `acdcnow/guestparking-web`.
4. **Repository permissions** → **Contents: Read-only**.
5. Generate the token and copy the value (starts with `github_pat_`).

Alternatively set `GH_TOKEN` or `GITHUB_TOKEN`:

```bash
export GH_TOKEN=github_pat_xxx
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/guestparking-install/main/install.sh)" \
  --domain parking.example.org
```

Fine-grained tokens return `404` for repositories they do not include. The
installer checks this and prints the required token settings.

## Proxmox LXC with local HTTPS

If the LXC has no public DNS name, use local mode. Caddy serves HTTPS for the
container's LAN IP with a locally generated self-signed certificate:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/guestparking-install/main/install.sh)" \
  --local
```

The installer auto-detects the first non-loopback IPv4 address. Override it with
`--local-address 192.168.1.50`. The URL is `https://192.168.1.50/`.

The server must expose HTTPS on **port 443**. If the probe reports the port as
busy, find the owner and stop or move that service first:

```bash
ss -ltnp | grep -E ':(80|443)\b'
```

If the owner is `caddy`, the installer can add another site and reload Caddy.

The first browser visit shows a certificate warning until the local certificate
is trusted. The installer copies the certificate to
`/etc/guestparking/guestparking-local-ca.crt`; import it into the client trust
store to remove the warning. This is the same approach as the Familienplan
self-signed certificate.

## External NGINX reverse proxy

NGINX can terminate the public certificate for `nord2gaeste.spdns.eu` and proxy
to the LXC on port 443. Configure the LXC in proxy mode:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/guestparking-install/main/install.sh)" \
  --proxy-domain nord2gaeste.spdns.eu \
  --local-address 10.0.0.177 \
  --reconfigure
```

This keeps Caddy on LXC port 443 with a self-signed backend certificate for the
domain and IP, and sets the application URL to `https://nord2gaeste.spdns.eu`.

NGINX must send the domain as both SNI and Host, and skip verification of the
backend's self-signed certificate:

```nginx
server {
    listen 443 ssl http2;
    server_name nord2gaeste.spdns.eu;

    ssl_certificate     /etc/letsencrypt/live/nord2gaeste.spdns.eu/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/nord2gaeste.spdns.eu/privkey.pem;

    location / {
        proxy_pass https://10.0.0.177:443;
        proxy_ssl_server_name on;
        proxy_ssl_name nord2gaeste.spdns.eu;
        proxy_ssl_verify off;
        proxy_http_version 1.1;
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
    }
}
```

`proxy_ssl_name` is required because Caddy selects the certificate and site by
the domain name; without it the TLS handshake fails with `unrecognized_name`.

## Options

```bash
... --probe                  # check the system only
... --dry-run                # show the plan without changes
... --update                 # update code, keep data and configuration
... --token <PAT>            # provide the token directly
... --repo owner/name        # use another source repository
... --ref main               # use another branch/tag
... --domain parking.example.org
... --local                  # Proxmox LXC HTTPS using the container IP
... --local-address 192.168.1.50
... --bind-address 10.0.0.177   # behind external NGINX
... --admin-email admin@example.org
... --smtp-host mail.example.org
... --smtp-port 587
... --smtp-secure 0
... --smtp-user seepark@example.org
... --smtp-from 'Seepark <seepark@example.org>'
... --no-caddy               # skip Caddy when another reverse proxy is used
... --reconfigure            # rewrite /etc/guestparking/guestparking.env
... --help
```

The `SMTP_PASSWORD` is prompted without echoing. It can be provided
non-interactively:

```bash
sudo -E GH_TOKEN=github_pat_xxx SMTP_PASSWORD='smtp-password' \
  bash -c "$(curl -fsSL https://raw.githubusercontent.com/acdcnow/guestparking-install/main/install.sh)" \
  --domain parking.example.org \
  --admin-email admin@example.org \
  --smtp-host mail.example.org \
  --smtp-user seepark@example.org \
  --smtp-from 'Seepark <seepark@example.org>'
```

## After installation

The installer prints the public URL. Initial admin login:

- Username: `admin`
- Password: `maxhpcs`

Change the password immediately after the first sign-in. The admin area also
contains database export/import and the automatic 14-day cleanup.

Service commands:

```bash
systemctl status guestparking
journalctl -u guestparking -n 60 --no-pager
systemctl restart guestparking
```

Caddy obtains and renews the HTTPS certificate automatically. DNS for the
chosen domain must point to the server and inbound TCP ports 80/443 must be
reachable.

## Troubleshooting

| Symptom | Solution |
| --- | --- |
| `Run this installer as root` | Run it inside the container/server as `root`. |
| `systemd is not running` | Use a normal Debian/Ubuntu LXC or VM, not a plain Docker container. |
| `The GitHub token cannot access ...` (404) | Add `acdcnow/guestparking-web` to the fine-grained token and set Contents read-only. |
| `The GitHub token is invalid or expired` (401) | Create a new token. |
| Ports 80/443 busy | Run `ss -ltnp \\| grep -E ':(80\\|443)\\b'`. If the owner is `caddy`, the installer can add another site and reload it. Otherwise stop the conflicting service or use `--no-caddy` with an existing reverse proxy. |\n| 512 MB RAM warning | The app can run, but 1 GB RAM or a small swap file is recommended for npm/Node.js. |
| Node.js installation fails | Retry, or check access to `deb.nodesource.com`. |
| Health check fails | Run `journalctl -u guestparking -n 60 --no-pager` and check `/etc/guestparking/guestparking.env`. |

## Files

- `install.sh` — one-command installer.
- Application source: private repository `acdcnow/guestparking-web`.
