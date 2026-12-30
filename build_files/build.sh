#!/bin/bash

set -ouex pipefail

# Copy the contents of system_files/ of the git repo to /
cp -avf "/ctx/system_files"/. /

### Install packages

# Packages can be installed from any enabled yum repo on the image.
# RPMfusion repos are available by default in ublue main images
# List of rpmfusion packages can be found here:
# https://mirrors.rpmfusion.org/mirrorlist?path=free/fedora/updates/43/x86_64/repoview/index.html&protocol=https&redirect=1

# this installs a package from fedora repos
dnf5 install -y ansible

# Grafana Alloy + Smallstep step CLI from vendor repos.
# Repo files are removed afterwards so they don't ship in the final image.
cat > /etc/yum.repos.d/grafana.repo <<'EOF'
[grafana]
name=grafana
baseurl=https://rpm.grafana.com
gpgcheck=1
gpgkey=https://rpm.grafana.com/gpg.key
EOF
cat > /etc/yum.repos.d/smallstep.repo <<'EOF'
[smallstep]
name=smallstep
baseurl=https://packages.smallstep.com/stable/fedora/
gpgcheck=1
gpgkey=https://packages.smallstep.com/keys/smallstep-0x889B19391F774443.gpg
EOF
dnf5 install -y alloy step-cli
rm -f /etc/yum.repos.d/grafana.repo /etc/yum.repos.d/smallstep.repo

# Alloy's RPM scriptlet does useradd + mkdir /var/lib/alloy, neither of which
# propagates to existing bootc deployments. The user/group and state dir are
# declared via sysusers.d/tmpfiles.d (system_files/usr/lib/...) instead, so
# strip what the scriptlet created. Service is intentionally left disabled;
# per-host config is handled by Ansible post-deploy.
rm -rf /var/lib/alloy
userdel alloy
if getent group alloy >/dev/null; then groupdel alloy; fi
# Don't leave the deleted group's GID on /etc/alloy; tmpfiles.d restores root:alloy at boot.
chown root:root /etc/alloy

# Use a COPR Example:
#
# dnf5 -y copr enable ublue-os/staging
# dnf5 -y install package
# Disable COPRs so they don't end up enabled on the final image:
# dnf5 -y copr disable ublue-os/staging

#### Example for enabling a System Unit File

# systemctl enable podman.socket

# dnf5 leaves state in /run and /var/lib/dnf/repos (countme files), which
# bootc lint flags (runtime-only dir / /var content without tmpfiles.d)
rm -rf /run/dnf /var/lib/dnf/repos
