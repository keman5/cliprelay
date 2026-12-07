#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
w=../../node_modules/.bin/wrangler
bucket=$(node --input-type=module -e '
  import { unstable_readConfig } from "wrangler";
  const config = unstable_readConfig({ config: "wrangler.jsonc" });
  const bucket = config.r2_buckets.find(entry => entry.binding === "BOX")?.bucket_name;
  if (!bucket) throw new Error("Wrangler config is missing its BOX bucket binding");
  process.stdout.write(bucket);
')
private_dir="${CLIPRELAY_CONFIG_DIR:-$HOME/.config/cliprelay-test}"
umask 077
mkdir -p "$private_dir"
secrets="$private_dir/worker-secrets.json"
if [[ ! -e "$secrets" ]]; then
  node -e 'require("fs").writeFileSync(process.argv[1],JSON.stringify({RELAY_TOKEN:require("crypto").randomBytes(32).toString("hex")}),{mode:0o600,flag:"wx"})' "$secrets"
fi
if ! "$w" r2 bucket list | awk '/^name:/ {print $2}' | grep -Fx "$bucket" >/dev/null; then
  "$w" r2 bucket create "$bucket"
fi
rules=$("$w" r2 bucket lifecycle list "$bucket")
if ! awk '/^name:/ {print $2}' <<<"$rules" | grep -Fx 'expire-queue' >/dev/null; then
  "$w" r2 bucket lifecycle add "$bucket" expire-queue v1/ --expire-days 7 --force
fi
if ! awk '/^name:/ {print $2}' <<<"$rules" | grep -Fx 'expire-store' >/dev/null; then
  "$w" r2 bucket lifecycle add "$bucket" expire-store store/ --expire-days 30 --force
fi
"$w" deploy --secrets-file "$secrets"
