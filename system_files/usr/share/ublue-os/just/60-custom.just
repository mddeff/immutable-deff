# immutable-deff custom recipes, imported by ujust (00-entry.just: import? 60-custom.just).
#
# Nothing site-specific lives here or in the image: CA URL, root fingerprint, gateway URL
# and identity are prompted for and stored only on the host (/etc/step, /etc/alloy).
#
# Testing from a checkout before baking (see README "Onboarding recipes"):
#   ZE_ASSETS=/usr/local/share/immutable-deff just -f system_files/usr/share/ublue-os/just/60-custom.just <recipe>

ze_assets := env("ZE_ASSETS", "/usr/share/immutable-deff")

# Enroll this machine with a step-ca CA (client cert + auto-renewal)
[group("Enrollment")]
ca-enroll:
    #!/usr/bin/bash
    set -euo pipefail
    S=/etc/step
    crt=$S/certs/host.crt key=$S/secrets/host.key
    step() { sudo env STEPPATH=$S /usr/bin/step "$@"; }

    # 1. Trust: bootstrap against the CA (pins its root by fingerprint).
    ca_url=""
    if sudo test -f $S/config/defaults.json; then
        ca_url=$(sudo jq -r '."ca-url"' $S/config/defaults.json)
        echo "Bootstrapped against: $ca_url"
        read -rp "Keep this CA? [Y/n] " a
        [[ ${a,,} == n* ]] && ca_url=""
    fi
    if [[ -z $ca_url ]]; then
        read -rp "CA URL (https://...): " ca_url
        [[ $ca_url == https://* ]] || { echo "CA URL must start with https://" >&2; exit 1; }
        ca_url=${ca_url%/}
        # Default the fingerprint to the root the CA serves right now. Verified TLS if this
        # machine already trusts the CA, else fetched unverified (trust on first use):
        # compare it with `step certificate fingerprint <root_ca.crt>` on a trusted box.
        live_fp=""
        if pem=$(curl -fsS --max-time 10 "$ca_url/roots.pem" 2>/dev/null); then
            how="TLS-verified"
        elif pem=$(curl -fsSk --max-time 10 "$ca_url/roots.pem" 2>/dev/null); then
            how="UNVERIFIED TLS, check it"
        else
            pem=""
        fi
        if [[ -n $pem ]]; then
            live_fp=$(printf '%s\n' "$pem" | /usr/bin/step certificate fingerprint /dev/stdin 2>/dev/null | head -n1)
            [[ -n $live_fp ]] && echo "CA serves root $live_fp ($how)"
        else
            echo "Couldn't fetch $ca_url/roots.pem; enter the fingerprint by hand."
        fi
        read -rp "Root CA SHA-256 fingerprint${live_fp:+ [$live_fp]}: " fp
        fp=${fp:-$live_fp}
        [[ $fp =~ ^[0-9a-fA-F]{64}$ ]] || { echo "Expected 64 hex characters" >&2; exit 1; }
        sudo install -d -m 0755 $S
        step ca bootstrap --ca-url "$ca_url" --fingerprint "$fp" --force
        # System trust (curl, dnf, containers, ...). Not needed by step or Alloy themselves.
        read -rp "Also add this root to the system trust store? [Y/n] " a
        if [[ ${a,,} != n* ]]; then step certificate install $S/certs/root_ca.crt; fi
    fi

    # 2. Identity: one DNS name, CN == only SAN (what the CA's template enforces).
    if sudo test -f $crt; then
        echo "Existing machine cert:"
        step certificate inspect --short $crt
        read -rp "Replace it? [y/N] " a
        [[ ${a,,} == y* ]] || exit 0
    fi
    default_cn=$(hostnamectl hostname)
    read -rp "Certificate name [$default_cn]: " cn
    cn=${cn:-$default_cn}
    cn=${cn,,}
    [[ $cn =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]{2,}$ ]] || { echo "'$cn' is not a fully qualified DNS name" >&2; exit 1; }
    read -rp "Provisioner [npe]: " prov
    prov=${prov:-npe}

    # 3. Issue. A one-time token comes from an admin box:
    #      step ca token <name> --provisioner <provisioner>
    #    or leave it blank and step prompts for the provisioner password.
    read -rsp "One-time token (blank = enter the provisioner password instead): " token; echo
    sudo install -d -m 0700 $S/secrets
    if [[ -n $token ]]; then
        step ca certificate "$cn" $crt $key --token "$token" --force
    else
        step ca certificate "$cn" $crt $key --provisioner "$prov" --force
    fi
    unset token
    sudo chmod 0600 $key

    # 4. Renewal.
    sudo systemctl daemon-reload
    sudo systemctl enable --now step-renew.timer
    echo
    step certificate inspect --short $crt
    echo "Renewal: step-renew.timer (next: $(systemctl show step-renew.timer -P NextElapseUSecRealtime))"

# Show the machine cert and its renewal state
[group("Enrollment")]
ca-status:
    #!/usr/bin/bash
    set -uo pipefail
    S=/etc/step
    if ! sudo test -f $S/certs/host.crt; then echo "Not enrolled (run: ujust ca-enroll)"; exit 1; fi
    sudo env STEPPATH=$S step certificate inspect --short $S/certs/host.crt
    echo "CA: $(sudo jq -r '."ca-url"' $S/config/defaults.json)"
    systemctl list-timers step-renew.timer --no-pager | head -2
    systemctl status step-renew.service --no-pager -n 5 2>/dev/null | sed -n '1,3p;/^$/,$p'

# Ship this machine's logs and metrics to a telemetry gateway (runs ca-enroll if needed)
[group("Enrollment")]
telemetry:
    #!/usr/bin/bash
    set -euo pipefail
    S=/etc/step E=/etc/alloy/telemetry.env
    cfg="{{ ze_assets }}/telemetry/config.alloy"
    sudo test -r "$cfg" || { echo "Missing $cfg" >&2; exit 1; }

    # Enroll first if there's no cert, or it has already expired (renewal can't fix that).
    if ! sudo test -f $S/certs/host.crt; then
        echo "No machine cert yet: enrolling first."
        {{ just_executable() }} -f "{{ justfile() }}" ca-enroll
    elif sudo env STEPPATH=$S /usr/bin/step certificate needs-renewal --expires-in 0s $S/certs/host.crt >/dev/null 2>&1; then
        echo "Machine cert has expired: re-enrolling first."
        {{ just_executable() }} -f "{{ justfile() }}" ca-enroll
    fi
    sudo test -f $S/certs/host.crt || { echo "Enrollment didn't produce a cert; stopping." >&2; exit 1; }

    current=$(sudo sed -n 's/^TELEMETRY_URL=//p' $E 2>/dev/null || true)
    read -rp "Telemetry gateway URL (https://...)${current:+ [$current]}: " url
    url=${url:-$current}
    url=${url%/}
    [[ $url == https://* ]] || { echo "Gateway URL must start with https://" >&2; exit 1; }

    # Prove the cert is accepted before enabling anything. An empty OTLP batch gets 200.
    # (The gateway also drops data from names it doesn't allowlist, still with a 200:
    #  this only proves the TLS/mTLS path.)
    echo "Checking mTLS to $url ..."
    code=$(sudo curl -sS -o /dev/null -w '%{http_code}' --max-time 15 \
        --cacert $S/certs/root_ca.crt --cert $S/certs/host.crt --key $S/secrets/host.key \
        -H 'Content-Type: application/json' --data '{}' "$url/v1/logs") || code=000
    [[ $code == 200 ]] || { echo "Gateway check failed (HTTP $code). Are you on-network or on VPN?" >&2; exit 1; }

    TELEMETRY_URL="$url" CREDENTIALS_DIRECTORY=/nonexistent \
        alloy validate --stability.level=public-preview "$cfg" >/dev/null

    printf '%s\n' \
        "# Written by 'ujust telemetry'. Overrides /etc/sysconfig/alloy." \
        "TELEMETRY_URL=$url" \
        "CONFIG_FILE=$cfg" \
        "CUSTOM_ARGS=--stability.level=public-preview" | sudo tee $E >/dev/null
    sudo chown root:alloy $E
    sudo chmod 0640 $E

    sudo systemctl daemon-reload
    sudo systemctl enable alloy.service
    sudo systemctl restart alloy.service
    sleep 5
    systemctl is-active --quiet alloy.service || { sudo journalctl -u alloy -n 30 --no-pager; exit 1; }
    cn=$(sudo env STEPPATH=$S step certificate inspect --format json $S/certs/host.crt | jq -r '.subject.common_name | if type == "array" then .[0] else . end')
    echo "Alloy is running and sending as '$cn'."
    echo "If the gateway doesn't allowlist '$cn' yet, it drops this data silently."
    echo "Check later with: ujust telemetry-status"

# Show whether telemetry is flowing
[group("Enrollment")]
telemetry-status:
    #!/usr/bin/bash
    set -uo pipefail
    echo "alloy: $(systemctl is-active alloy.service) / $(systemctl is-enabled alloy.service 2>/dev/null)"
    sudo sed -n 's/^TELEMETRY_URL=/gateway: /p' /etc/alloy/telemetry.env 2>/dev/null
    curl -s --max-time 3 http://127.0.0.1:12345/metrics \
        | grep -E '^otelcol_exporter_(sent|send_failed)_(log_records|metric_points)_total|^otelcol_exporter_queue_size' \
        | sed 's/{.*}//' | awk '{a[$1]+=$2} END {for (k in a) printf "  %-50s %d\n", k, a[k]}' | sort
    echo "recent warnings:"
    sudo journalctl -u alloy -p warning --since -1h -n 10 --no-pager -q || true

# Stop shipping telemetry (keeps the machine cert)
[group("Enrollment")]
telemetry-disable:
    #!/usr/bin/bash
    set -euo pipefail
    sudo systemctl disable --now alloy.service
    sudo rm -f /etc/alloy/telemetry.env
    echo "Telemetry off. Queued data in /var/lib/alloy/data is kept; the cert and its renewal are untouched."
