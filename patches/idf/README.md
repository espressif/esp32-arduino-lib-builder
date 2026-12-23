# ESP-IDF patches

Every `*.diff` here is applied by `build.sh` right after the ESP-IDF tree is
resolved: each patch is checked with `git apply --reverse --check` first (so
rebuilds with `-s` and patches already merged upstream are skipped cleanly,
even on shallow clones). The build tries `git apply --index` from the root of
`$IDF_PATH` and falls back to `git apply --3way` if the direct application fails.

These are fixes the Arduino core needs before they reach the pinned ESP-IDF. Drop
a file once the fix is merged and the pin moves, because `--reverse --check`
skips patches already in the tree.

## Active patches

Applied on every build.

| File | Why it is here |
| --- | --- |
| `kernel_h_cpp_cast_only.diff` | Shared `esp_ble_iso`: cast `mutex->handle` (`void *`) to `SemaphoreHandle_t` in `components/bt/esp_ble_iso/include/zephyr/kernel.h` (lines 81, 90, 105) so C++ translation units such as `BLEIso.cpp` compile without `-fpermissive`. Header-only with zero runtime `.c` changes, kept temporarily until upstream ESP-IDF merges the fix. |

## Disabled patches

Kept for reference but not applied. Each file ends in `.diff.disabled`, so the
`*.diff` glob does not match it. To enable one, drop the suffix.

| File | Why it is here |
| --- | --- |
| `bluedroid_le_audio_iso_gatt.diff.disabled` | Bluedroid LE Audio: publish the ACL to the ISO host at GATTC connect, complete CIS channels when the ACL is lost, wait for service deletion, serve GATTS requests from the adapter-created table, report a clean end of discovery for a characteristic without descriptors, map `LE Set Host Feature` `Command Disallowed` to `-EBUSY` and check `BTM_GetNumAclLinks()` before `iso_disable_cis()` on deinit, and mark `bluedroid/server.h` UUID string helpers `const char *`. |
| `le_audio_api_fixes.diff.disabled` | Shared `esp_ble_audio` / `esp_ble_iso`: clean up registered profile callbacks on `esp_ble_audio_common_deinit()` before host/lib teardown (keeping duplicate registration in an active session an error, using mutable static callback slots for non-unregisterable profiles, and resetting link flags whose prebuilt `lib_*_deinit()` clears internal callback lists); and fix C++ / `-Wdiscarded-qualifiers` compilation issues in `audio.h`, `init.c`, and `zephyr/kernel.h` (casting MPL strings in `init.c` and `void *` mutex handles in `kernel.h` without altering `lib_abi.h`). |
| `nimble_le_audio_lifecycle_discovery.diff.disabled` | NimBLE LE Audio: reset NimBLE's GATTS table in `bt_le_nimble_audio_init()` and propagate `-EBUSY` on active GAP/ACL/CIS-host-feature state, free and zero prior session profile GATT definitions after `ble_gatts_free_svcs()`, guard `iso_disable_cis()` against live NimBLE ACLs, fix teardown ordering for callbacks and the host mutex, reset subscription state between sessions, guard the host lock, preserve errno in the PACS API, report clean end of discovery without descriptors, and make GATT NRP remove idempotent after disconnect (duplicate complete is a no-op instead of `-ENODEV`). The `bt_le_iso_init()` error-path callback cleanup is already in `release/v6.1` (`9ba3d1106f1` / `idf/ble_iso_pa_sync_adapt_v6.1`, including TX-complete unset and `iso_features_unset()`), so that hunk is not in this patch. |
| `protocomm_nimble_ext_adv.diff.disabled` | NimBLE protocomm: use the extended advertising APIs when `CONFIG_BT_NIMBLE_EXT_ADV` is enabled (including removing the configured instance in `protocomm_ble_stop()` even when a connection already stopped advertising with `BLE_HS_EALREADY`). The legacy `ble_gap_adv_set_fields()` is compiled out in that configuration, so WiFiProv/network provisioning previously failed with `Error setting advertisement data; rc = 8` (`BLE_HS_ENOTSUP`). |
| `bluedroid_btm_sec_free_dev_mitm.diff.disabled` | Bluedroid: clear `security_required` in `btm_sec_free_dev()`. `btm_ble_io_capabilities_req()` ORs `BTM_SEC_IN_MITM` from that field into every pairing request/response, so a record reused for the same peer (deferred bond delete racing a fast reconnect, or a lingering record the list removal skipped) would otherwise force MITM on a re-pairing whose application explicitly asked for none. `btm_ble_set_encryption()` re-arms whatever each new pairing or encryption actually needs. |
| `bluedroid_smp_preserve_bond_on_reenc.diff.disabled` | Bluedroid: gate `btm_sec_clear_ble_keys(p_dev_rec)` in `smp_check_auth_req()` on `SMP_PAIR_FLAG_ENC_AFTER_PAIR` (upstream `0b5fbc1f0f7` / `326f946b359`, [esp-idf#19303](https://github.com/espressif/esp-idf/issues/19303), [esp-idf#19286](https://github.com/espressif/esp-idf/issues/19286)). Commit `5ed6b8dc0c1` (`f864615d7d9`) moved bond replacement into `smp_check_auth_req()`, which also runs on every pure LTK-reuse re-encryption (`smp_link_encrypted()`), wiping `p_dev_rec->ble.keys` and the controller resolving-list IRK in RAM on the first bonded reconnect and breaking subsequent reconnects. Applies on `v6.1.1` / pre-fix `v6.2` tags and auto-skips on `release/v6.1` HEAD where `0b5fbc1f0f7` is merged. |
| `bluedroid_smp_sc_no_bond_no_ltk.diff.disabled` | Bluedroid: do not save `BTM_LE_KEY_LENC` or `BTM_LE_KEY_PENC` or enter `SMP_BOND_REQ_EVT` in `smp_check_auth_req()` unless both peers negotiated `SMP_AUTH_BOND` (BT Core Spec Vol 3, Part H, 2.3.5.1 and 3.5.1). Without this fix, LE Secure Connections arms `SMP_SEC_KEY_TYPE_ENC` on non-bonded pairings, causing subsequent connections to reuse the non-bonded LTK instead of pairing. Kept temporarily until upstream ESP-IDF merges the fix. |
| `btdm_osal_eventq_multicore.diff.disabled` | BTDM controller OSAL (`esp32s31`, `esp32h4`): replace the FreeRTOS `QueueHandle_t` drain-and-reinsert workaround in `btdm_osal_freertos` with an intrusive singly-linked list, per-queue `portMUX_TYPE` spinlock, and binary wakeup semaphore (mirroring `bt_osal_freertos`), unlink queued events on callout/event reset/deinit, and track `s_btdm_osal_intr_nest` per core (`portNUM_PROCESSORS`). Fixes `wr_btdm_osal_eventq_remove` (`btdm_osal_freertos.c:243`) multi-core assertions when NimBLE GAP commands run synchronously on Core 1 while the controller task pops events on Core 0. |

To refresh a patch that no longer applies:

```bash
cd "$IDF_PATH"
git checkout -- . && git status
git apply --3way ../../../patches/idf/<name>.diff[.disabled]   # resolve conflicts
git diff > ../../../patches/idf/<name>.diff[.disabled]
```

The patches are generated against the pinned commit, so they apply cleanly there.
Direct application also works on other revisions when the hunk context matches,
even if a three-way merge against the patch's base would conflict.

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
