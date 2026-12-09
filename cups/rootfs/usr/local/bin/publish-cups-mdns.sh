#!/usr/bin/with-contenv bash
# shellcheck shell=bash
set -euo pipefail

# shellcheck source=/dev/null
source /usr/lib/bashio/bashio.sh

# Publishes CUPS shared printers to the HOST Avahi/mDNS stack via D-Bus.
# Requires host_dbus: true in config.yaml so /run/dbus/system_bus_socket is
# available. This avoids running a competing Avahi daemon inside the container.

STATE_FILE="/tmp/cups_printers_mdns.state"
CUPS_CONFIG_DIR="/data/cups/config"
PRINTERS_CONF="/etc/cups/printers.conf"
DBUS_SOCKET="/run/dbus/system_bus_socket"
DEBUG_LOGGING="$(bashio::config 'debug_logging')"

# Pids of active avahi-publish-service processes, keyed by queue name.
declare -A PUBLISHER_PIDS

debug_log() {
  if [[ "${DEBUG_LOGGING}" == "true" ]]; then
    bashio::log.info "[debug] $*"
  fi
}

debug_verify_published_printers() {
  local printer_state="$1"
  local ipp_browse
  local universal_browse
  local queue
  local info
  local model
  local color
  local duplex
  local display_name

  if [[ "${DEBUG_LOGGING}" != "true" ]]; then
    return
  fi

  ipp_browse="$(avahi-browse -rt _ipp._tcp 2>&1 || true)"
  universal_browse="$(avahi-browse -rt _universal._sub._ipp._tcp 2>&1 || true)"

  debug_log "mDNS browse _ipp._tcp output: ${ipp_browse//$'\n'/ ; }"
  debug_log "mDNS browse _universal._sub._ipp._tcp output: ${universal_browse//$'\n'/ ; }"

  while IFS='|' read -r queue info model color duplex; do
    [[ -z "${queue}" ]] && continue
    display_name="${queue} @ Home Assistant"

    if grep -Fq -- "${display_name}" <<< "${ipp_browse}"; then
      debug_log "verified via mDNS browse: ${display_name} is visible in _ipp._tcp"
    else
      bashio::log.warning "[debug] mDNS browse did not find ${display_name} in _ipp._tcp"
    fi

    if grep -Fq -- "${display_name}" <<< "${universal_browse}"; then
      debug_log "verified via mDNS browse: ${display_name} is visible in _universal._sub._ipp._tcp"
    else
      bashio::log.warning "[debug] mDNS browse did not find ${display_name} in _universal._sub._ipp._tcp"
    fi
  done <<< "${printer_state}"
}

publish_printer() {
  local queue="$1"
  local display_name="$2"
  local rp="$3"
  local note="$4"
  local ty="$5"
  local pdl="$6"
  local color="$7"
  local duplex="$8"

  # Build TXT record key=value pairs as separate arguments.
  # avahi-publish-service takes: name type port [txt...]
  avahi-publish-service \
    --no-fail \
    --subtype=_universal._sub._ipp._tcp \
    "${display_name}" \
    "_ipp._tcp" \
    631 \
    "txtvers=1" \
    "rp=${rp}" \
    "note=${note}" \
    "ty=${ty}" \
    "pdl=${pdl}" \
    "URF=none" \
    "Color=${color}" \
    "Duplex=${duplex}" \
    "product=(${ty})" \
    "qtotal=1" \
    "printer-state=3" \
    "printer-type=0x809006" \
    &
  PUBLISHER_PIDS["${queue}"]=$!
  debug_log "started publisher pid=${PUBLISHER_PIDS[${queue}]} queue=${queue} rp=${rp} color=${color} duplex=${duplex}"
}

publishers_healthy() {
  local queue

  [[ -S "${DBUS_SOCKET}" ]] || return 1
  [[ ${#PUBLISHER_PIDS[@]} -gt 0 ]] || return 1

  for queue in "${!PUBLISHER_PIDS[@]}"; do
    kill -0 "${PUBLISHER_PIDS[$queue]}" 2>/dev/null || return 1
  done

  return 0
}

get_shared_printers() {
  if [[ ! -f "${PRINTERS_CONF}" ]]; then
    return
  fi

  awk '
    function flush() {
      if (in_printer && shared == "Yes") {
        print name "|" info "|" model
      }
    }
    /^<Printer / || /^<DefaultPrinter / {
      flush()
      in_printer=1
      name=$2
      sub(/>$/, "", name)
      shared="No"
      info=""
      model=""
      next
    }
    in_printer && $1 == "Shared" {
      shared=$2
      next
    }
    in_printer && $1 == "Info" {
      sub(/^Info /, "")
      info=$0
      next
    }
    in_printer && $1 == "MakeModel" {
      sub(/^MakeModel /, "")
      model=$0
      next
    }
    /^<\/Printer>/ || /^<\/DefaultPrinter>/ {
      flush()
      in_printer=0
      next
    }
    END {
      flush()
    }
  ' "${PRINTERS_CONF}"
}

detect_color_duplex() {
  local queue="$1"
  local opts

  opts="$(lpoptions -p "${queue}" -l 2>/dev/null || true)"

  COLOR="F"
  DUPLEX="F"

  if echo "${opts}" | grep -Eiq '(Color(Model|Mode)|print-color-mode)'; then
    if echo "${opts}" | grep -Eiq '(CMYK|RGB|Color|AutoColor|color)'; then
      COLOR="T"
    fi
  fi

  if echo "${opts}" | grep -Eiq '(Duplex|sides|two-sided)'; then
    DUPLEX="T"
  fi
}

build_state() {
  while IFS='|' read -r queue info model; do
    [[ -z "${queue}" ]] && continue
    detect_color_duplex "${queue}"
    printf '%s|%s|%s|%s|%s\n' "${queue}" "${info}" "${model}" "${COLOR}" "${DUPLEX}"
  done < <(get_shared_printers)
}

stop_all_publishers() {
  for queue in "${!PUBLISHER_PIDS[@]}"; do
    debug_log "stopping publisher pid=${PUBLISHER_PIDS[$queue]} queue=${queue}"
    kill "${PUBLISHER_PIDS[$queue]}" 2>/dev/null || true
  done
  PUBLISHER_PIDS=()
}

wait_for_dbus() {
  until [[ -S "${DBUS_SOCKET}" ]]; do
    debug_log "waiting for host D-Bus socket at ${DBUS_SOCKET}"
    sleep 2
  done
  debug_log "host D-Bus socket is available"
}

sync_printers() {
  local printer_state
  printer_state="$(build_state | sort || true)"
  debug_log "computed printer state: ${printer_state:-<empty>}"

  if [[ -f "${STATE_FILE}" ]] && [[ "$(cat "${STATE_FILE}")" == "${printer_state}" ]] && publishers_healthy; then
    debug_log "publisher state unchanged and healthy; skipping republish"
    return
  fi

  stop_all_publishers

  if [[ -z "${printer_state}" ]]; then
    debug_log "no shared printers detected; clearing published state"
    printf '%s' "${printer_state}" > "${STATE_FILE}"
    return
  fi

  wait_for_dbus

  while IFS='|' read -r queue info model color duplex; do
    [[ -z "${queue}" ]] && continue

    local display_name rp pdl note ty
    display_name="${queue} @ Home Assistant"
    rp="printers/${queue}"
    pdl="application/pdf,image/urf,image/jpeg,image/png,application/postscript,application/octet-stream"
    note="${info:-${queue}}"
    ty="${model:-CUPS Printer}"

    publish_printer "${queue}" "${display_name}" "${rp}" "${note}" "${ty}" "${pdl}" "${color}" "${duplex}"
  done <<< "${printer_state}"

  # Give avahi-publish-service a moment to connect; if it dies immediately,
  # keep retrying on the next loop instead of caching a broken state.
  sleep 1

  if publishers_healthy; then
    debug_log "publisher processes are healthy; caching current state"
    printf '%s' "${printer_state}" > "${STATE_FILE}"
    debug_verify_published_printers "${printer_state}"
  else
    bashio::log.warning "mDNS publisher failed to stay alive; will retry on next sync"
    rm -f "${STATE_FILE}"
  fi
}

wait_for_cups() {
  until lpstat -r >/dev/null 2>&1; do
    sleep 2
  done
}

wait_for_changes() {
  if command -v inotifywait >/dev/null 2>&1; then
    inotifywait -qq -e close_write,create,delete,move "${CUPS_CONFIG_DIR}" || true
  else
    sleep 15
  fi
}

trap stop_all_publishers EXIT INT TERM

wait_for_cups
wait_for_dbus
debug_log "cups-mdns publisher started"

while true; do
  sync_printers
  wait_for_changes
done
