#!/usr/bin/env bash
# Prepares a throwaway Mac: the stand-in AI takes the place of api.openai.com, so the key page works without an account.
#   setup.sh DIR
set -euo pipefail
[ "${CI:-}" = true ] || { echo "setup.sh changes /etc/hosts and the trusted certificates: only for a throwaway Mac (CI=true)" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
dir=$1
mkdir -p "$dir/secret"
bash "$here/cert.sh" "$dir/secret" api.openai.com
sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain "$dir/secret/ca.pem"
echo "127.0.0.1 api.openai.com" | sudo tee -a /etc/hosts > /dev/null
sudo dscacheutil -flushcache; sudo killall -HUP mDNSResponder || true
sudo nohup python3 -u "$here/ai.py" 443 "$dir/ai.log" "$dir/secret/cert.pem" "$dir/secret/key.pem" > "$dir/ai.out" 2>&1 &
curl --silent --show-error --fail --retry 20 --retry-connrefused --retry-delay 1 --max-time 30 \
  --cacert "$dir/secret/ca.pem" https://api.openai.com/v1/models > /dev/null
# curl reads its own list of certificates. What counts is that the Mac itself trusts this one, as Heron asks the Mac.
security verify-cert -c "$dir/secret/cert.pem" -p ssl -s api.openai.com || echo "the Mac does not trust the stand-in: Heron will refuse it too"
echo "the stand-in answers"
