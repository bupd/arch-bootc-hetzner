#!/bin/bash
set -euo pipefail

# Stop a bad image before it is published. Runs inside the image, changes nothing.
#
# Usage:
#   ./scripts/check-image.sh <image>

IMAGE="${1:?Usage: $0 <image>}"

echo "## Checking $IMAGE"
sudo podman run --rm -i --network=none --entrypoint /bin/bash "$IMAGE" -euo pipefail -s <<'EOF'
errors=0
fail() { echo "[FAIL] $1"; errors=1; }

case "$(awk -F: '$1 == "root" {print $2}' /etc/shadow)" in
    '!'* | '*'*) echo "[OK]   root is locked" ;;
    *) fail "root is not locked" ;;
esac

# /usr holds only packaged files. Upstream packages ship test keys there.
found="$(find / -xdev -path /usr -prune -o \( \
    -name '.claude.json*' -o -name .credentials.json -o -name .git-crypt \
    -o -name .netrc -o -name auth.json -o -path '*/.docker/config.json' \
    -o -path '*/private-keys-v1.d/*.key' -o -name 'ssh_host_*_key' \
    \) -print)"
if [ -n "$found" ]; then
    fail "files that must not be published:"
    echo "$found"
else
    echo "[OK]   no credential files"
fi

rc=0
keys="$(grep -rlIsE '^-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY( BLOCK)?-----' /etc /var /opt)" || rc=$?
if [ -n "$keys" ]; then
    fail "private keys:"
    echo "$keys"
elif [ "$rc" -gt 1 ]; then
    fail "could not read all files while looking for private keys"
else
    echo "[OK]   no private keys"
fi

bootc container lint < /dev/null || fail "bootc container lint"
exit "$errors"
EOF
