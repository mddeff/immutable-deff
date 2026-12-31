# immutable-deff

My spin of Ublue bluefin-dx
## Onboarding recipes (`ujust ca-enroll`, `ujust telemetry`)

Client-side enrollment for a step-ca CA and a mTLS telemetry gateway. The image carries
no site data: CA URL, root fingerprint, identity and gateway URL are prompted for and
stored only on the host.

| recipe | does |
|---|---|
| `ca-enroll` | `step ca bootstrap` (root pinned by fingerprint; defaults to the root the CA serves live, TLS-verified if already trusted) into `/etc/step`, issues a client cert (`/etc/step/certs/host.crt`, key in `/etc/step/secrets/`, root-only) from a one-time token or the provisioner password, enables `step-renew.timer` |
| `ca-status` | cert subject/validity, CA, renewal timer |
| `telemetry` | runs `ca-enroll` first if there is no cert or it has expired, then checks mTLS to the gateway, writes `/etc/alloy/telemetry.env`, enables Alloy with `/usr/share/immutable-deff/telemetry/config.alloy` (journal + host/self metrics, on-disk queue for offline) |
| `telemetry-status` / `telemetry-disable` | sent/failed counters and recent warnings / turn it off |

Files: `usr/share/ublue-os/just/60-custom.just`, `usr/share/immutable-deff/telemetry/`,
`usr/lib/systemd/system/step-renew.{service,timer}`,
`usr/lib/systemd/system/alloy.service.d/20-telemetry.conf` (cert via `LoadCredential`;
inert until `/etc/alloy/telemetry.env` exists).

Server side (not in this repo): the CA's provisioner must allow the cert name, and the
gateway must allowlist it, or the data is dropped (HTTP 200, silently).

### Testing on a host before baking

```sh
# stage (paths the alloy user can read; /etc units shadow /usr/lib ones)
sudo install -d /usr/local/share/immutable-deff
sudo cp -r system_files/usr/share/immutable-deff/telemetry /usr/local/share/immutable-deff/
sudo cp system_files/usr/lib/systemd/system/step-renew.{service,timer} /etc/systemd/system/
sudo install -d /etc/systemd/system/alloy.service.d
sudo cp system_files/usr/lib/systemd/system/alloy.service.d/20-telemetry.conf /etc/systemd/system/alloy.service.d/
sudo systemctl daemon-reload

alias J="just -f system_files/usr/share/ublue-os/just/60-custom.just"   # alias: zsh does not word-split $J
ZE_ASSETS=/usr/local/share/immutable-deff J ca-enroll
ZE_ASSETS=/usr/local/share/immutable-deff J telemetry
J telemetry-status

# unstage after the image ships these (the /etc copies would shadow image updates)
sudo rm /etc/systemd/system/step-renew.{service,timer} /etc/systemd/system/alloy.service.d/20-telemetry.conf
sudo rm -r /usr/local/share/immutable-deff
sudo sed -i 's|^CONFIG_FILE=.*|CONFIG_FILE=/usr/share/immutable-deff/telemetry/config.alloy|' /etc/alloy/telemetry.env
sudo systemctl daemon-reload && sudo systemctl restart alloy
```
