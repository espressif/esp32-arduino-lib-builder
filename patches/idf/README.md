# ESP-IDF patches

Every `*.diff` here is applied by `build.sh` right after the ESP-IDF tree is
resolved: each patch is checked with `git apply --reverse --check` first (so
rebuilds with `-s` and patches already merged upstream are skipped cleanly,
even on shallow clones), and otherwise applied with `git apply --3way` from
the root of `$IDF_PATH`.

These are fixes the Arduino core needs before they reach the pinned ESP-IDF. Drop
a file once the fix is merged and the pin moves; forgetting to is not fatal,
because `--reverse --check` skips patches already in the tree.

## Patches

| File | Why it is here |
| --- | --- |
| `ble_iso_init_err_cleanup.diff` | Shared `esp_ble_iso`: clean up TX completion callback, registered `iso_cb`, and controller ISO host features when `bt_le_iso_init()` fails (upstream `78de701d28a`, `release/v6.2` backport MR `!55641`), so subsequent `bt_le_iso_init()` retries do not fail with `IsoCbRegExist`. Split into its own patch so `git apply --reverse --check` auto-skips it once `!55641` merges. |
| `bluedroid_le_audio_iso_gatt.diff` | Bluedroid LE Audio: publish the ACL to the ISO host at GATTC connect, complete CIS channels when the ACL is lost, expose `bt_iso_big_tail_cb()` for pre-v4.5.0 broadcast-sink BIG callback re-arming, wait for service deletion, serve GATTS requests from the adapter-created table, report a clean end of discovery for a characteristic without descriptors, map `LE Set Host Feature` `Command Disallowed` to `-EBUSY` and check `BTM_GetNumAclLinks()` before `iso_disable_cis()` on deinit, and mark `bluedroid/server.h` UUID string helpers `const char *`. |
| `le_audio_api_fixes.diff` | Shared `esp_ble_audio` / `esp_ble_iso`: clean up registered profile callbacks on `esp_ble_audio_common_deinit()` before host/lib teardown (keeping duplicate registration in an active session an error, using mutable static callback slots for non-unregisterable profiles, and gating v4.4.1 vs v4.5.0 `libble_audio.a` behavior on `LIB_EXPORTS_H_` for callback-list resets, broadcast-sink BIG callback re-arming, and TBS/CCP URI trailing-comma normalization + `0x2BB6` wire stripping so the patch works both before and after Zephyr LE Audio v4.5.0 MR `!55084` merges); and fix C++ / `-Wdiscarded-qualifiers` compilation issues in `audio.h`, `init.c`, and `zephyr/kernel.h` without altering `lib_abi.h`. |
| `nimble_le_audio_lifecycle_discovery.diff` | NimBLE LE Audio: reset NimBLE's GATTS table in `bt_le_nimble_audio_init()` and propagate `-EBUSY` on active GAP/ACL/CIS-host-feature state, free and zero prior session profile GATT definitions after `ble_gatts_free_svcs()` (compatible with both pre- and post-`!55084` HAS handle guards), guard `iso_disable_cis()` against live NimBLE ACLs, fix teardown ordering for callbacks and the host mutex, reset subscription state between sessions, guard the host lock, preserve errno in the PACS API, report clean end of discovery without descriptors, and make GATT NRP remove idempotent after disconnect (duplicate complete is a no-op instead of `-ENODEV`). |
| `protocomm_nimble_ext_adv.diff` | NimBLE protocomm: use the extended advertising APIs when `CONFIG_BT_NIMBLE_EXT_ADV` is enabled (including removing the configured instance in `protocomm_ble_stop()` even when a connection already stopped advertising with `BLE_HS_EALREADY`). The legacy `ble_gap_adv_set_fields()` is compiled out in that configuration, so WiFiProv/network provisioning previously failed with `Error setting advertisement data; rc = 8` (`BLE_HS_ENOTSUP`). |
| `bluedroid_btm_sec_free_dev_mitm.diff` | Bluedroid: clear `security_required` in `btm_sec_free_dev()`. `btm_ble_io_capabilities_req()` ORs `BTM_SEC_IN_MITM` from that field into every pairing request/response, so a record reused for the same peer (deferred bond delete racing a fast reconnect, or a lingering record the list removal skipped) would otherwise force MITM on a re-pairing whose application explicitly asked for none. `btm_ble_set_encryption()` re-arms whatever each new pairing or encryption actually needs. |
| `bluedroid_smp_preserve_bond_on_reenc.diff` | Bluedroid: gate `btm_sec_clear_ble_keys(p_dev_rec)` in `smp_check_auth_req()` on `SMP_PAIR_FLAG_ENC_AFTER_PAIR` (upstream `0b5fbc1f0f7` / `326f946b359`, `release/v6.2` backport MR `!54908`, [esp-idf#19303](https://github.com/espressif/esp-idf/issues/19303), [esp-idf#19286](https://github.com/espressif/esp-idf/issues/19286)). Commit `5ed6b8dc0c1` (`f864615d7d9`) moved bond replacement into `smp_check_auth_req()`, which also runs on every pure LTK-reuse re-encryption (`smp_link_encrypted()`), wiping `p_dev_rec->ble.keys` and the controller resolving-list IRK in RAM on the first bonded reconnect and breaking subsequent reconnects. Applies on pre-fix `release/v6.2` and auto-skips once `!54908` merges (as on `release/v6.1` HEAD). |
| `bluedroid_smp_sc_no_bond_no_ltk.diff` | Bluedroid: do not save `BTM_LE_KEY_LENC` / `BTM_LE_KEY_PENC` or enter `SMP_BOND_REQ_EVT` in `smp_check_auth_req()` unless both peers negotiated `SMP_AUTH_BOND` (BT Core Spec Vol 3, Part H, §2.3.5.1 / §3.5.1). Previously, LE Secure Connections unconditionally armed `SMP_SEC_KEY_TYPE_ENC` even on `No Bonding` pairings, setting `BTM_SEC_LE_LINK_KEY_KNOWN` in BTM RAM without an NVS bond entry and causing subsequent connections (including a later `SMP_AUTH_BOND` session with the same peer) to reuse the non-bonded LTK via `HCI_LE_Start_Encryption` instead of pairing. |
| `btdm_osal_eventq_multicore.diff` | BTDM controller OSAL (`esp32s31`, `esp32h4`): replace the FreeRTOS `QueueHandle_t` drain-and-reinsert workaround in `btdm_osal_freertos` with an intrusive singly-linked list, per-queue `portMUX_TYPE` spinlock, and binary wakeup semaphore (mirroring `bt_osal_freertos`), unlink queued events on callout/event reset/deinit, and track `s_btdm_osal_intr_nest` per core (`portNUM_PROCESSORS`). Fixes `wr_btdm_osal_eventq_remove` (`btdm_osal_freertos.c:243`) multi-core assertions when NimBLE GAP commands run synchronously on Core 1 while the controller task pops events on Core 0. |

To refresh a patch that no longer applies:

```bash
cd "$IDF_PATH"
git checkout -- . && git status
git apply --3way ../../../patches/idf/<name>.diff   # resolve conflicts
git diff > ../../../patches/idf/<name>.diff
```

The patches are generated against the pinned commit, so they apply cleanly there.
On a drifted tree they fall back to a three-way merge.

## Error-propagation contract (for upstream review)

`esp_err_t` is `int`, and these wrappers propagate the underlying negative
errno instead of flattening to `ESP_FAIL` — but only where a caller must
branch on it:

- `esp_ble_audio_common_init()` returns `-EBUSY` when GAP/ACL state forbids
  the GATT reset, so callers can retry later instead of treating a busy host
  as a dead one. `ESP_OK` (0) still means success everywhere.
- The PACS setters return raw `err` so `-EALREADY` stays distinguishable
  (first-value-wins re-commit), instead of collapsing every failure mode.
- `*_register_cb()` keeps the old contract: any lib error (including a
  duplicate within an active session) surfaces as `ESP_FAIL`. The tracking
  tables only decide *deinit cleanup*, never success masking — a full table
  refuses with `-ENOMEM` before touching the lib, so no untracked
  registration can leak past deinit. Duplicate registration stays an error;
  idempotent teardown (e.g. NRP remove after disconnect) returns 0.
