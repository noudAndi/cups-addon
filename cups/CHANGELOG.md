# Changelog

All notable changes to this add-on are documented in this file.

The format is based on Keep a Changelog.

## [Unreleased]

## [2.1.7]

### Changed
- AirPrint/Bonjour announcements now come from cupsd itself. The add-on runs a private D-Bus system bus so cupsd can register with its own avahi-daemon. This replaces the static Avahi service files (`cups-mdns` publisher) of 2.0.x–2.1.6.

### Fixed
- iOS showed an empty printer name and dropped the selection: `printer-dns-sd-name` is only set when cupsd registers the printer itself. Native registration also announces `_ipps`, the UUID and the real IPP capabilities.

Note: the Bonjour name is now "<Description> @ <add-on hostname>". Set the printer description in CUPS to change it.

## [2.1.6]

### Fixed
- iOS/iPadOS showed the printer twice and dropped the selection: the AirPrint announcement now includes the printer's `UUID` (matching IPP `printer-uuid`), so iOS links the Bonjour entry to the IPP printer. `note` now carries the printer location (as cupsd does), and `adminurl`, `priority`, `kind` and `PaperMax` were added.

## [2.1.5]

### Fixed
- AirPrint from iPhone/iPad: the announcement lists `image/urf` again and publishes real `URF` capabilities (`W8`, plus `SRGB24` for color and `DM1` for duplex printers) instead of `URF=none`. With 2.1.4, iOS did not submit jobs.

## [2.1.4]

This release merges the 2.0.x hotfix line back into 2.1 and reverts the host-Avahi approach of 2.1.0–2.1.3.

### Changed
- mDNS/AirPrint announcement uses the add-on's own Avahi daemon again (as in 2.0.x). Home Assistant OS has no Avahi daemon on the host (mDNS is handled by systemd-resolved), so publishing via host D-Bus (2.1.0–2.1.3) never registered any printer. `host_dbus` was removed.
- The `<Limit>` rules now sit inside a `<Policy default>` block. Before, cupsd ignored them as "Unknown directive" and used built-in defaults. Removed the invalid `JobSheets` directive.
- Avahi's bundled `ssh`/`sftp-ssh` example services are no longer announced.

### Added
- cupsd also listens on IPv6 (`[::]:631`), and local IPv6 subnets are allowed (`Allow @LOCAL`). mDNS publishes AAAA records, so clients may connect via IPv6.
- `debug_logging` option (from 2.1.2): extra add-on diagnostics and `LogLevel debug2`.
- The mDNS publisher re-checks every 5 minutes and re-creates missing service files.

### Fixed
- Mono printers were announced as color (`Color=T`), and printers without an installed duplexer as duplex. Color now comes from the PPD's `*ColorDevice` flag, and duplex requires an enabled duplexer.
- The TXT record no longer lists `image/urf` in `pdl` (contradicted `URF=none`).
- Includes all 2.0.1–2.0.3 fixes: preserved job history (no endless iOS reprints), default `BUILD_FROM`, and a local domain socket for web-UI admin operations.

## [2.1.3]

### Added
- Debug mode now performs active `avahi-browse` checks for `_ipp._tcp` and `_universal._sub._ipp._tcp` and logs whether each expected printer is actually discoverable via mDNS.

## [2.1.2]

### Added
- Added a `debug_logging` option to enable extra add-on diagnostics for CUPS startup and mDNS publishing.

### Changed
- Managed `cupsd.conf` now tracks the debug setting and automatically updates `LogLevel` when `debug_logging` changes.

## [2.1.1]

### Fixed
- Host Avahi publishing now waits for the host D-Bus socket before attempting registration.
- mDNS registration is retried when publisher processes fail instead of caching a broken published state.
- Restored missing IPP/AirPrint metadata, including `txtvers=1`, `URF=none`, and the `_universal._sub._ipp._tcp` subtype.

## [2.1.0]

> 2.1.0–2.1.3 published via host Avahi and did not work on Home Assistant OS; reverted in 2.1.4.

### Changed
- Replaced the in-container Avahi daemon with direct D-Bus registration via `avahi-publish-service` against the host mDNS stack. This eliminates the competing mDNS daemon warnings and makes printer advertisement more reliable on Home Assistant OS.
- Added `host_dbus: true` to allow the add-on to reach the host D-Bus socket.
- Removed `avahi` daemon package; `avahi-tools` is retained for `avahi-publish-service`.

## [2.0.3]

### Fixed
- Adding or modifying printers via the web interface failed at the final step with a repeated credentials prompt: the CGI's internal request to cupsd was rejected (401) because cupsd had no local domain socket. The managed `cupsd.conf` now also listens on `/run/cups/cups.sock`.

## [2.0.2]

### Fixed
- Add-on failed to build on current Supervisor versions (`base name ($BUILD_FROM) should not be blank`) because the Supervisor no longer provides a default base image. The Dockerfile now defaults to the multi-arch `ghcr.io/home-assistant/base:3.24`.

## [2.0.1]

### Fixed
- Jobs from iOS/iPadOS (AirPrint) were printed endlessly because completed jobs were purged immediately (`PreserveJobHistory No`), so the client could not see the final job state and resubmitted. Job history is now preserved (without job files, max. 100 jobs). The managed `cupsd.conf` is regenerated automatically on start (a backup of the previous file is written).

## [2.0.0]

### Added
- Optional Avahi-based mDNS publishing for configured CUPS printers.
- Event-driven service refreshes using inotify.

### Changed
- Stable release of the 2.0 generation.
- Improved CUPS startup and runtime behavior for Home Assistant environments.
- Updated repository metadata and developer tooling for local development.

### Fixed
- Preserved CUPS printers and classes across upgrades and restarts.
- Improved Web UI and add-on configuration compatibility with Home Assistant Supervisor.
- Resolved Avahi startup issues and improved CUPS plus Avahi integration.

## [2.0.0-rc.3]

### Added (2.0.0-rc.3)
- Added `inotify-tools` to support event-driven AirPrint/Avahi service refreshes.

### Changed (2.0.0-rc.3)
- Updated mDNS service generation to use CUPS printer metadata and only publish shared printers.
- Switched Avahi service refresh from fixed polling to inotify-based updates (with polling fallback).

## [2.0.0-rc.2]

### Fixed (2.0.0-rc.2)
- Resolved `webui` validation by using Home Assistant's required placeholder format.
- Removed deprecated add-on config fields/architectures to clear Supervisor warnings.
- Replaced unsupported `avahi-daemon --no-dbus` CLI flag with config-based `enable-dbus=no` to restore Avahi startup.

### Changed (2.0.0-rc.2)
- Updated HP driver installation to pull `hplip` from Alpine edge repositories.
- Clarified documentation around `hpcups` availability depending on Alpine package availability.
- Added a first-start warning in add-on metadata reminding users to change the default admin password before starting.

## [2.0.0-rc.1]

### Added (2.0.0-rc.1)
- Optional Avahi-based mDNS publishing for configured CUPS printers (`enable_avahi`).
- Automatic mDNS service generation from configured CUPS queues.
- CUPS web UI metadata (`webui`) for direct access from Home Assistant.
- Managed `cupsd.conf` template and automatic managed-config updates.

### Changed (2.0.0-rc.1)
- Repository URLs updated to `https://github.com/noudAndi/cups-addon`.
- CUPS startup moved to supervised `s6` service mode.
- Add-on defaults now enforce authenticated CUPS admin access.

## [1.0.0]

### Added (1.0.0)
- Initial release of the Home Assistant CUPS Print Server add-on.
