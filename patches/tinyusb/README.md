# TinyUSB patches

Every `*.diff` here is applied by `tools/update-components.sh` right after TinyUSB
is cloned or pulled, with `git apply` from the root of
`components/arduino_tinyusb/tinyusb`.

These are fixes the Arduino core needs before they reach upstream TinyUSB. Drop a
file once the fix is available upstream and a normal update brings it in on its
own. Forgetting to is not fatal: a patch whose fix is already in the tree is
detected and skipped, while a patch that neither applies nor is present is stale
and does stop the build — refresh it by hand.

The clone is treated as build output: `update-components.sh` resets and cleans it
before pulling, so anything edited there by hand is lost on the next build. Change
the patch, not the clone. To refresh a patch that no longer applies:

```bash
cd components/arduino_tinyusb/tinyusb
git checkout -- . && git pull --ff-only
git apply --3way ../../../patches/tinyusb/<name>.diff   # resolve conflicts
git diff -- src > ../../../patches/tinyusb/<name>.diff
```

## Patches

- `dwc2_esp32_fs_trdt_and_isr.diff` (`src/portable/synopsys/dwc2/dwc2_esp32.h`): scales Full-Speed `GUSBCFG.TRDT` (`USBTRDTIM`) from `esp_clk_apb_freq()` in `dwc2_phy_update()` when AHB/APB runs below 60 MHz (fixing Isochronous IN CRC16 transaction errors on ESP32-H4's 32 MHz bus and reduced-clock FS configurations while keeping `TRDT = 5` at `>= 60 MHz`), and isolates DCD/HCD ISR wrappers per translation unit (`TUSB_DCD_H_` / `TUSB_HCD_H_`) so Device-only and Host-only builds never pull in the opposite controller driver even at `-O0`.
- `weak_unused_drivers.diff` (`src/tusb_option.h`, `src/tusb.c`, `src/device/usbd.c`, `src/host/usbh.c`): adds opt-in `CFG_TUSB_DRIVER_WEAK` (default `0`) providing portable weak fallback stub definitions for Device/Host role entry points and API-driven built-in class drivers so prebuilt static archives (`libarduino_tinyusb.a`) omit unreferenced roles and class drivers (keeping callback-only `dfu_rtd` and `hub` strong).
