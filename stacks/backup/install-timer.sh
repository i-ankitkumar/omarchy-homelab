#!/usr/bin/env bash
# Install the backup timer as a systemd --user unit. No root required.
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
UNIT_DIR="$HOME/.config/systemd/user"
mkdir -p "$UNIT_DIR"

for u in omarchy-homelab-backup.service omarchy-homelab-backup.timer; do
  install -m 644 "$REPO_DIR/stacks/backup/$u" "$UNIT_DIR/$u"
  echo "installed $UNIT_DIR/$u"
done

systemctl --user daemon-reload
systemctl --user enable --now omarchy-homelab-backup.timer

echo
echo "timer status:"
systemctl --user list-timers omarchy-homelab-backup.timer --no-pager

# Without this the timer dies at logout and never fires.
if ! grep -q '^Linger=yes' < <(loginctl show-user "$USER" 2>/dev/null); then
  echo
  echo "NOTE: lingering is off, so the timer stops when you log out."
  echo "Enable it with:  sudo loginctl enable-linger $USER"
fi
