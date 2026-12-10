#!/usr/bin/with-contenv bash
# shellcheck shell=bash
set -euo pipefail

SERVICES_DIR="/etc/avahi/services"
SERVICE_TEMPLATE="/etc/avahi/templates/cups-printer.service.template"
STATE_FILE="/tmp/cups_printers_mdns.state"
CUPS_CONFIG_DIR="/data/cups/config"
PRINTERS_CONF="/etc/cups/printers.conf"

# shellcheck source=/dev/null
source /usr/lib/bashio/bashio.sh
DEBUG_LOGGING="$(bashio::config 'debug_logging')"

debug_log() {
  if [[ "${DEBUG_LOGGING}" == "true" ]]; then
    bashio::log.info "[debug] $*"
  fi
}

MDNS_HOST="$(hostname).local"

mkdir -p "${SERVICES_DIR}"

if [[ ! -f "${SERVICE_TEMPLATE}" ]]; then
  echo "Missing service template: ${SERVICE_TEMPLATE}" >&2
  exit 1
fi

xml_escape() {
  printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e "s/'/\&apos;/g" -e 's/"/\&quot;/g'
}

safe_slug() {
  printf '%s' "$1" | tr -cs 'A-Za-z0-9._-' '_'
}

sed_escape_replacement() {
  printf '%s' "$1" | sed -e 's/[&|\\]/\\&/g'
}

render_service_file() {
  local queue="$1"
  local display_name="$2"
  local rp="$3"
  local note="$4"
  local ty="$5"
  local pdl="$6"
  local urf="$7"
  local color="$8"
  local duplex="$9"
  local uuid="${10}"
  local adminurl="${11}"
  local file_name
  local escaped_name
  local escaped_rp
  local escaped_note
  local escaped_ty
  local escaped_product
  local escaped_pdl
  local escaped_urf
  local escaped_color
  local escaped_duplex
  local product

  file_name="${SERVICES_DIR}/cups-printer-$(safe_slug "${queue}").service"
  escaped_name="$(xml_escape "${display_name}")"
  escaped_rp="$(xml_escape "${rp}")"
  escaped_note="$(xml_escape "${note}")"
  escaped_ty="$(xml_escape "${ty}")"
  product="(${ty})"
  escaped_product="$(xml_escape "${product}")"
  escaped_pdl="$(xml_escape "${pdl}")"
  escaped_urf="$(xml_escape "${urf}")"
  escaped_color="$(xml_escape "${color}")"
  escaped_duplex="$(xml_escape "${duplex}")"

  sed \
    -e "s|__DISPLAY_NAME__|$(sed_escape_replacement "${escaped_name}")|g" \
    -e "s|__RP__|$(sed_escape_replacement "${escaped_rp}")|g" \
    -e "s|__NOTE__|$(sed_escape_replacement "${escaped_note}")|g" \
    -e "s|__TY__|$(sed_escape_replacement "${escaped_ty}")|g" \
    -e "s|__PRODUCT__|$(sed_escape_replacement "${escaped_product}")|g" \
    -e "s|__PDL__|$(sed_escape_replacement "${escaped_pdl}")|g" \
    -e "s|__URF__|$(sed_escape_replacement "${escaped_urf}")|g" \
    -e "s|__COLOR__|$(sed_escape_replacement "${escaped_color}")|g" \
    -e "s|__DUPLEX__|$(sed_escape_replacement "${escaped_duplex}")|g" \
    -e "s|__UUID__|$(sed_escape_replacement "$(xml_escape "${uuid}")")|g" \
    -e "s|__ADMINURL__|$(sed_escape_replacement "$(xml_escape "${adminurl}")")|g" \
    -e '/<txt-record>UUID=<\/txt-record>/d' \
    "${SERVICE_TEMPLATE}" > "${file_name}"
}

get_shared_printers() {
  if [[ ! -f "${PRINTERS_CONF}" ]]; then
    return
  fi

  awk '
    function flush() {
      if (in_printer && shared == "Yes") {
        print name "|" info "|" location "|" uuid "|" model
      }
    }
    /^<Printer / || /^<DefaultPrinter / {
      flush()
      in_printer=1
      name=$2
      sub(/>$/, "", name)
      shared="No"
      info=""
      location=""
      uuid=""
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
    in_printer && $1 == "Location" {
      sub(/^Location /, "")
      location=$0
      next
    }
    in_printer && $1 == "UUID" {
      uuid=$2
      sub(/^urn:uuid:/, "", uuid)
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
  local ppd="/etc/cups/ppd/${queue}.ppd"
  local opts
  local duplex_line
  local duplexer_line

  COLOR="F"
  DUPLEX="F"

  # Color: trust the PPD's *ColorDevice flag (option names like "ColorModel"
  # exist on mono printers too and must not count as color support).
  if [[ -f "${ppd}" ]] && grep -Eiq '^\*ColorDevice:[[:space:]]*True' "${ppd}"; then
    COLOR="T"
  fi

  # Duplex: a two-sided choice must exist, and an optional duplexer
  # (OptionDuplex/Duplexer Installed) must be enabled if the PPD has one.
  opts="$(lpoptions -p "${queue}" -l 2>/dev/null || true)"
  duplex_line="$(grep -Ei '^(Duplex|sides)/' <<< "${opts}" || true)"
  duplexer_line="$(grep -Ei '^OptionDuplex/' <<< "${opts}" || true)"

  if grep -Eiq '(DuplexNoTumble|DuplexTumble|two-sided)' <<< "${duplex_line}"; then
    if [[ -z "${duplexer_line}" ]] || grep -Eiq '\*(True|Installed)' <<< "${duplexer_line}"; then
      DUPLEX="T"
    fi
  fi
}

build_state() {
  while IFS='|' read -r queue info location uuid model; do
    [[ -z "${queue}" ]] && continue

    detect_color_duplex "${queue}"
    printf '%s|%s|%s|%s|%s|%s|%s\n' "${queue}" "${info}" "${location}" "${uuid}" "${model}" "${COLOR}" "${DUPLEX}"
  done < <(get_shared_printers)
}

remove_stale_services() {
  find "${SERVICES_DIR}" -maxdepth 1 -type f -name 'cups-printer-*.service' -delete
}

wait_for_cups() {
  until lpstat -r >/dev/null 2>&1; do
    sleep 2
  done
}

sync_printers() {
  local printer_state
  local new_state
  local queue
  local info
  local model
  local color
  local duplex
  local display_name
  local rp
  local pdl
  local urf
  local note
  local location
  local uuid
  local adminurl
  local ty

  printer_state="$(build_state | sort || true)"
  new_state="${printer_state}"

  if [[ -f "${STATE_FILE}" ]] && [[ "$(cat "${STATE_FILE}")" == "${new_state}" ]] \
    && [[ -z "${printer_state}" || -n "$(find "${SERVICES_DIR}" -maxdepth 1 -name 'cups-printer-*.service' -print -quit)" ]]; then
    return
  fi

  debug_log "publishing printer state: ${printer_state:-<none>}"

  remove_stale_services

  if [[ -n "${printer_state}" ]]; then
    while IFS='|' read -r queue info location uuid model color duplex; do
      [[ -z "${queue}" ]] && continue

      display_name="${queue} @ Home Assistant"
      rp="printers/${queue}"
      # iOS/iPadOS only submits jobs when image/urf (Apple Raster) is listed and
      # URF describes real capabilities; CUPS converts image/urf itself.
      pdl="application/pdf,image/urf,image/jpeg,image/png,application/postscript,application/octet-stream"
      urf="V1.4,CP1,PQ3-4-5,RS300,W8"
      [[ "${color}" == "T" ]] && urf+=",SRGB24"
      [[ "${duplex}" == "T" ]] && urf+=",DM1"
      # iOS matches the Bonjour entry to the IPP printer via UUID; note is
      # the location, as announced by cupsd itself.
      note="${location:-${info:-${queue}}}"
      adminurl="http://${MDNS_HOST}:631/${rp}"
      ty="${model:-CUPS Printer}"

      render_service_file "${queue}" "${display_name}" "${rp}" "${note}" "${ty}" "${pdl}" "${urf}" "${color}" "${duplex}" "${uuid}" "${adminurl}"
    done <<< "${printer_state}"
  fi

  printf '%s' "${new_state}" > "${STATE_FILE}"
}

wait_for_changes() {
  if command -v inotifywait >/dev/null 2>&1; then
    # Periodic timeout so PPD/option changes and lost service files are
    # picked up even without a write to the config directory.
    inotifywait -qq -t 300 -e close_write,create,delete,move "${CUPS_CONFIG_DIR}" || true
  else
    sleep 15
  fi
}

wait_for_cups

while true; do
  sync_printers
  wait_for_changes
done
