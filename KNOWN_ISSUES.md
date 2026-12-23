# Known ESP-IDF issues

The patches in `patches/idf/` are currently parked with a `.disabled` suffix,
so the build uses the pinned ESP-IDF tree unmodified. `build.sh` still applies
any `*.diff` it finds there; drop the suffix to re-enable one. `master` tracks
the IDF release used by the latest Arduino release (currently `release/v6.1`);
`release/v6.2` tracks IDF `release/v6.2`. The snapshots reviewed were
`f055aa2808c` (v6.1) and `6b6da3bcfd2` (v6.2). An MR merged to `master`
does not put the fix in either release branch.

If reusing an ESP-IDF tree from an older patched build, switch to a clean
checkout before rebuilding. `build.sh` does not remove existing local edits.

## Open upstream work

The following ESP-IDF MRs target `master`. These are known limitations from
the patch audit, not a hardware test result for the unpatched SDKs.

- **NimBLE BLE provisioning:** WiFiProv can fail to start advertising with
  extended advertising enabled. MR `!54549`.
- **NimBLE LE Audio lifecycle:** Starting or restarting audio can fail with
  active GAP/ACL state, stale GATT registrations, or leftover subscriptions.
  Some descriptor-less characteristics also fail discovery. MR `!54323`.
  Before adopting dynamic registration in Arduino, check coexistence with
  application GATT services. A local v6.2 backport asserted on ESP32-S31
  when audio started during advertising; this was not an unpatched SDK result.
- **LE Audio PACS:** GATT can expose PACS before the application registers
  its capabilities. MR `!55711`.
- **LE Audio API errors:** Some profile APIs return generic errors instead
  of telling callers why an operation failed. MR `!55712`.
  The proposed mapping folds `-EALREADY` and `-EBUSY` into
  `ESP_ERR_INVALID_STATE`. Arduino uses those distinct results to handle
  PACS recommits and retry busy starts, so the contract needs coordination.
- **LE Audio teardown and build compatibility:** Callbacks can outlive
  teardown or cause duplicate-registration errors on restart. The MR also
  covers C++ header compatibility and an ESP32-H4 ISO task stack fault.
  MR `!55698`.
- **Bluedroid LE Audio:** CIS channels can fail to clean up on disconnect,
  and GATT discovery or service-table access can fail. MR `!54322`.
- **Bluedroid pairing:** Re-pairing after bond removal can inherit an old
  MITM requirement. MR `!55696`. Secure Connections without bonding can also
  retain key state that affects subsequent pairing. MR `!56436`.
- **BT controller on ESP32-S31 and ESP32-H4:** The event queue can assert
  when Bluetooth work runs across cores. MR `!55697`.

## Release-specific status

- **Bluedroid bonded reconnects:** Key retention is fixed in the reviewed
  v6.1 snapshot. The reviewed v6.2 snapshot predates the merged backport
  MR `!54908`. See [esp-idf#19303](https://github.com/espressif/esp-idf/issues/19303).
- **LE ISO init retry:** A failed init can leave a callback registered and
  block the next attempt (`IsoCbRegExist`). The fix is present in the
  reviewed v6.1 snapshot and merged on IDF `master` in MR `!55514`.
  The reviewed v6.2 snapshot lacks it; the v6.2 backport MR `!55641`
  was closed without merging.
- **Arduino OpenThread build on v6.1:** The Arduino snapshot `1e991baf7`
  uses `otInstanceIsInitialized()`, which the reviewed IDF v6.1 OpenThread
  revision does not provide. This affected the local ESP32-S31 SDK build.
