#!/bin/bash
# Railway wrapper for Fleet: migrate, create the first admin privately, then serve.
set -u
port=${PORT:-8080}
private=127.0.0.1:18080
fleet_pid=
notice_pid=
trim_pid=

log() { echo "[railway] $*" >&2; }

stop_fleet() {
  if [[ -n $fleet_pid ]]; then
    kill -TERM "$fleet_pid" 2>/dev/null
    wait "$fleet_pid" 2>/dev/null
    fleet_pid=
  fi
}
stop_notice() {
  if [[ -n $notice_pid ]]; then
    kill -TERM "$notice_pid" 2>/dev/null
    wait "$notice_pid" 2>/dev/null
    notice_pid=
  fi
}
shutdown() {
  stop_fleet
  stop_notice
  [[ -n $trim_pid ]] && kill "$trim_pid" 2>/dev/null
  exit 0
}
trap shutdown TERM INT

# A small page on PORT that says what is wrong, instead of a crash loop.
# The same page answers Railway's healthcheck, so the deploy stays reachable.
show_notice() {
  log "Fleet setup: $1"
  mkdir -p /tmp/notice
  printf '<!doctype html><meta charset="utf-8"><title>Fleet setup</title><main style="font:18px system-ui;margin:10%% auto;max-width:36em"><h1>Fleet setup</h1><p>%s</p><p>Check your Railway variables and the deploy logs, then redeploy.</p></main>\n' "$1" > /tmp/notice/index.html
  cp /tmp/notice/index.html /tmp/notice/healthz
  printf 'E404:/tmp/notice/index.html\n' > /tmp/notice.conf
  if [[ -z $notice_pid ]] || ! kill -0 "$notice_pid" 2>/dev/null; then
    su-exec fleet busybox-extras httpd -f -p "$port" -h /tmp/notice -c /tmp/notice.conf &
    notice_pid=$!
  fi
}
# For settings only a redeploy can fix: keep the page up and stop.
fatal() {
  stop_fleet
  show_notice "$1"
  while :; do wait "$notice_pid"; sleep 5; show_notice "$1"; done
}

limit=$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo max)
if [[ $limit =~ ^[0-9]+$ ]]; then
  if (( limit < 400000000 )); then
    fatal 'Fleet needs more memory. Give the Fleet service at least 0.5 GB of RAM.'
  fi
  # Ask Go to collect garbage harder before it reaches the service's memory limit.
  [[ -n ${GOMEMLIMIT:-} ]] || export GOMEMLIMIT=$(( limit * 70 / 100 / 1048576 ))MiB
fi

for var in FLEET_MYSQL_ADDRESS FLEET_MYSQL_USERNAME FLEET_MYSQL_PASSWORD FLEET_MYSQL_DATABASE FLEET_REDIS_ADDRESS; do
  [[ -n ${!var:-} ]] || fatal "Restore $var on the Fleet service. It should reference the MySQL or Redis service."
done
key=${FLEET_SERVER_PRIVATE_KEY:-}
(( ${#key} >= 32 )) || fatal 'Set FLEET_SERVER_PRIVATE_KEY to at least 32 random characters. Never change it once Fleet has stored data.'

# Settings Fleet 5 refuses to start with. Old Fleet 4 guides still suggest some of them.
for var in FLEET_OSQUERY_ENABLE_ASYNC_HOST_PROCESSING FLEET_UPGRADES_ALLOW_MISSING_MIGRATIONS; do
  [[ -z ${!var:-} ]] || fatal "Remove $var. Fleet 5 no longer supports it."
done

mkdir -p /data/vulndbs /data/installers /data/icons /data/logs
rm -rf /data/lost+found
chown -R fleet:fleet /data

# Railway counts cached file pages as memory. The vulnerability feeds (~1 GB) are
# rewritten regularly, so drop their cache every 15 minutes.
(
  while sleep 900; do
    find /data -type f -exec dd if={} iflag=nocache count=0 status=none \; 2>/dev/null
  done
) &
trim_pid=$!

# Returns 0 when Fleet answered /healthz on the given address.
wait_healthy() {
  local addr=$1 i
  for i in $(seq 1 120); do
    kill -0 "$fleet_pid" 2>/dev/null || return 1
    [[ $(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://$addr/healthz") == 200 ]] && return 0
    sleep 1
  done
  return 1
}

# Turns Fleet's startup errors into a sentence for the notice page.
explain() {
  case $1 in
    *'Access denied'*) echo 'MySQL refused the login. FLEET_MYSQL_USERNAME and FLEET_MYSQL_PASSWORD should reference the MySQL service variables.' ;;
    *'Unknown database'*) echo 'The database named in FLEET_MYSQL_DATABASE does not exist on the MySQL service.' ;;
    *WRONGPASS*|*NOAUTH*|*'invalid password'*|*'invalid username-password'*) echo 'Redis refused the password. FLEET_REDIS_PASSWORD should reference the Redis service password.' ;;
    *edis*'no such host'*|*edis*'connection refused'*|*edis*'i/o timeout'*) echo "Redis is not reachable at $FLEET_REDIS_ADDRESS. Check that the Redis service is running." ;;
    *'no such host'*|*'connection refused'*|*'i/o timeout'*) echo "MySQL is not reachable at $FLEET_MYSQL_ADDRESS. Check that the MySQL service is running." ;;
    *private_key*|*'private key'*) echo 'Fleet rejected FLEET_SERVER_PRIVATE_KEY. Use at least 32 random characters.' ;;
    *) echo 'Fleet could not start. Check the deploy logs for the error.' ;;
  esac
}

valid_password() {
  local p=$1
  (( ${#p} >= 12 && ${#p} <= 72 )) && [[ $p =~ [0-9] && $p =~ [[:punct:]] ]]
}

# First admin through upstream's setup API, on loopback only. Fleet registers
# the setup endpoint only while the users table is empty, so the public server
# started afterwards has no setup route at all.
create_admin() {
  local email=${ADMIN_EMAIL:-} pass=${ADMIN_PASSWORD:-} url=${SERVER_URL:-} org=${ORG_NAME:-}
  [[ $email =~ ^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$ ]] || fatal 'Set ADMIN_EMAIL to the email address the first admin signs in with.'
  valid_password "$pass" || fatal 'Set ADMIN_PASSWORD to 12–72 characters including a number and a symbol, as Fleet requires.'
  [[ $url =~ ^https://[a-zA-Z0-9.-]+(:[0-9]+)?$ ]] || fatal 'Set SERVER_URL to https:// followed by your domain, without a trailing slash.'
  [[ -n $org && ${#org} -le 100 ]] || org=Fleet
  local body response token
  # Fleet blocks its own client from loopback addresses, so the starter
  # library step of setup is skipped here; the address is fixed right after.
  body=$(jq -n --arg e "$email" --arg p "$pass" --arg o "$org" --arg u "http://$private" \
    '{admin:{admin:true,email:$e,name:"Admin",password:$p,password_confirmation:$p},org_info:{org_name:$o},server_url:$u}')
  response=$(printf '%s' "$body" | curl -s --max-time 120 -H 'Content-Type: application/json' --data-binary @- "http://$private/api/v1/setup")
  token=$(printf '%s' "$response" | jq -r '.token // empty' 2>/dev/null)
  if [[ -z $token ]]; then
    log "setup answered: $(printf '%s' "$response" | jq -c '.errors // .message // .' 2>/dev/null | head -c 400)"
    return 1
  fi
  jq -n --arg u "$url" '{server_settings:{server_url:$u}}' |
    curl -s --max-time 30 -o /dev/null -X PATCH -H "Authorization: Bearer $token" \
      -H 'Content-Type: application/json' --data-binary @- "http://$private/api/latest/fleet/config"
  curl -s --max-time 10 -o /dev/null -X POST -H "Authorization: Bearer $token" "http://$private/api/latest/fleet/logout"
  log "Created the first admin $email. Fleet's web address is $url."
}

boot() {
  local out
  log 'Running fleet prepare db.'
  out=$(su-exec fleet fleet prepare db --no-prompt 2>&1)
  local rc=$?
  printf '%s\n' "$out" | tail -n 5 >&2
  if (( rc != 0 )); then
    show_notice "$(explain "$out")"
    return 1
  fi

  # Start privately to check the database for users before anyone can connect.
  # Its log stays in a file unless it fails: stopping it makes upstream log an
  # "unlock failed" line for every scheduled job.
  FLEET_SERVER_ADDRESS=$private su-exec fleet fleet serve > /tmp/fleet-private.log 2>&1 &
  fleet_pid=$!
  if ! wait_healthy "$private"; then
    stop_fleet
    grep -v 'unlock failed' /tmp/fleet-private.log | tail -n 20 >&2
    show_notice "$(explain "$(tail -n 40 /tmp/fleet-private.log)")"
    return 1
  fi
  local setup
  setup=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://$private/setup")
  if [[ $setup == 200 ]]; then
    if ! create_admin; then
      stop_fleet
      show_notice 'Creating the first admin failed. Check ADMIN_EMAIL, ADMIN_PASSWORD and the deploy logs.'
      return 1
    fi
    setup=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://$private/setup")
  fi
  if [[ $setup != 307 ]]; then
    stop_fleet
    show_notice 'Fleet setup did not close. Check the deploy logs.'
    return 1
  fi
  stop_fleet

  stop_notice
  log "Starting Fleet on port $port."
  FLEET_SERVER_ADDRESS=":$port" su-exec fleet fleet serve &
  fleet_pid=$!
  wait "$fleet_pid"
  fleet_pid=
  show_notice 'Fleet stopped. It restarts in 30 seconds. Check the deploy logs if this repeats.'
  return 1
}

# MySQL or Redis may still be starting, or be redeployed later: keep trying.
while :; do
  boot
  sleep 30
done
