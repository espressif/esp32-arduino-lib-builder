# ESP32 Arduino Lib Builder [![ESP32 Arduino Libs CI](https://github.com/espressif/esp32-arduino-lib-builder/actions/workflows/push.yml/badge.svg)](https://github.com/espressif/esp32-arduino-lib-builder/actions/workflows/push.yml)

This repository contains the scripts that produce the libraries included with esp32-arduino.

Tested on Ubuntu (32 and 64 bit), Raspberry Pi and MacOS.

### Build on Ubuntu and Raspberry Pi
```bash
sudo apt-get install git wget curl libssl-dev libncurses-dev flex bison gperf python python-pip python-setuptools python-serial python-click python-cryptography python-future python-pyparsing python-pyelftools cmake ninja-build ccache jq
sudo pip install --upgrade pip
git clone https://github.com/espressif/esp32-arduino-lib-builder
cd esp32-arduino-lib-builder
./build.sh
```

### Using the User Interface

You can more easily build the libraries using the user interface found in the `tools/config_editor/` folder.
It is a Python script that allows you to select and edit the options for the libraries you want to build.
The script has mouse support and can also be pre-configured using the same command line arguments as the `build.sh` script.
For more information and troubleshooting, please refer to the [UI README](tools/config_editor/README.md).

To use it, follow these steps:

1. Make sure you have the following prerequisites:
  - Python 3.9 or later
  - All the dependencies listed in the previous section

2. Install the required UI packages using `pip install -r tools/config_editor/requirements.txt`.

3. Execute the script `tools/config_editor/app.py` from any folder. It will automatically detect the path to the root of the repository.

4. Configure the compilation and ESP-IDF options as desired.

5. Click on the "Compile Static Libraries" button to start the compilation process.

6. The script will show the compilation output in a new screen. Note that the compilation process can take many hours, depending on the number of libraries selected and the options chosen.

7. If the compilation is successful and the option to copy the libraries to the Arduino Core folder is enabled, it will already be available for use in the Arduino IDE. Otherwise, you can find the compiled libraries in the `esp32-arduino-libs` folder alongside this repository.
  - Note that the copy operation doesn't currently support the core downloaded from the Arduino IDE Boards Manager, only the manual installation from the [`arduino-esp32`](https://github.com/espressif/arduino-esp32) repository.

### ESP32-C5 Matter

`-t esp32c5` compiles Matter twice (Wi-Fi, then Matter-over-Thread) and publishes both archives in one `esp32c5/` folder: `libespressif__esp_matter.wifi.a` and `libespressif__esp_matter.thread.a`. `configs/defconfig.esp32c5_mot` is the Thread recipe used by that second compile.

**Arduino IDE:** Tools → Matter Network → Wi-Fi or Thread (`boards.txt` also has Disabled, which does not link a Matter `.a`).

**pioarduino:** `pioarduino-build.py` links `.wifi.a` unless the sketch defines `ARDUINO_MATTER_NETWORK_THREAD` (then `.thread.a`). There is no unsuffixed `libespressif__esp_matter.a` on C5.

### CHIPoBLE Matter NimBLE (`libbt.matter.a`)

**Low-RAM targets only:** set `"bt_matter_harvest": true` in `configs/builds.json` for **esp32c3**, **esp32c5**, and **esp32h2**. The builder runs a second **idf-libs** pass and publishes **`libbt.matter.a`** beside **`libbt.a`**.

All other chips keep the default **`libbt.a`** only (no harvest pass).

Harvest appends **`configs/defconfig.bt_matter_chipoble`**; suffix **`matter`** is fixed in `build.sh`. Only **`"bt_matter_harvest": true`** is set per target in `builds.json`.

Published link flags: **`flags/ld_libs`** only (includes **`-lbt`**). Harvest targets also ship **`lib/libbt.matter.a`**.

**Arduino IDE** (`tools/configure_link_libs.sh` / `.cmd` at `recipe.hooks.linking.prelink`):

1. If `{build.path}/libraries/Matter` exists **and** **`lib/libbt.matter.a`** exists → copy **`flags/ld_libs`** to `link_libs.rsp` with **`-lbt`** replaced by **`-lbt.matter`** (token match; does not affect **`-lbtbb`**, etc.).
2. Else → **`flags/ld_libs`** unchanged (Matter on S3/C6/S31 keeps **`-lbt`** / **`libbt.a`**).

### ESP-Hosted co-processor firmware

ESP32-P4 builds also run `tools/build-hosted.sh` (or `-b hosted` on its own). It builds the ESP-Hosted slave app (`slave/` of the `espressif/esp_hosted` component) for the Wi-Fi co-processors, **esp32c5** and **esp32c6**, and publishes it as `hosted/<target>-v<version>.bin`, the image the core installs on the co-processor.

The slave's own `sdkconfig.defaults` and `sdkconfig.defaults.<target>` apply first, then **`configs/defconfig.hosted`**. That file enables Wi-Fi Enterprise (`CONFIG_ESP_WIFI_ENTERPRISE_SUPPORT`), which the slave turns off by default, so `WiFi.begin()` with WPA2-Enterprise works on the ESP32-P4.

### Documentation

See [Known ESP-IDF issues](KNOWN_ISSUES.md) for limitations in the pinned upstream SDKs used by this builder, and for the ESP-IDF patches currently parked under `patches/idf/`.

For more information about how to use the Library builder, please refer to this [Documentation page](https://docs.espressif.com/projects/arduino-esp32/en/latest/lib_builder.html?highlight=lib%20builder)
