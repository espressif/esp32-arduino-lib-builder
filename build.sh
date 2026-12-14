#!/bin/bash

if ! [ -x "$(command -v python3)" ]; then
    echo "ERROR: python is not installed or not in PATH! Please install python first."
    exit 1
fi

if ! [ -x "$(command -v git)" ]; then
    echo "ERROR: git is not installed or not in PATH! Please install git first."
    exit 1
fi

if ! [ -x "$(command -v ninja)" ]; then
    echo "ERROR: ninja is not installed or not in PATH! Please install ninja first."
    exit 1
fi

# Fixes building some components. See https://github.com/espressif/arduino-esp32/issues/10167
export IDF_COMPONENT_OVERWRITE_MANAGED_COMPONENTS=1

CCACHE_ENABLE=1
KEEP_BUILD=${AR_KEEP_BUILD:-1}
FORCE_CLEAN=${AR_FORCE_CLEAN:-0}

TARGET="all"
BUILD_TYPE="all"
BUILD_DEBUG="default"
SKIP_ENV=0
COPY_OUT=0
ARCHIVE_OUT=0
if [ -z $DEPLOY_OUT ]; then
    DEPLOY_OUT=0
fi

function print_help() {
    echo "Usage: build.sh [-s] [-n] [-A <arduino_branch>] [-I <idf_branch>] [-D <debug_level>] [-i <idf_commit>] [-c <path>] [-t <target>] [-b <build|menuconfig|reconfigure|idf-libs|copy-bootloader|mem-variant|hosted|srmodels_bin>] [config ...]"
    echo "       -s     Skip installing/updating of ESP-IDF and all components"
    echo "       -n     Disable ccache"
    echo "       -A     Set which branch of arduino-esp32 to be used for compilation"
    echo "       -I     Set which branch of ESP-IDF to be used for compilation"
    echo "       -i     Set which commit of ESP-IDF to be used for compilation"
    echo "       -e     Archive the build to dist"
    echo "       -d     Deploy the build to github arduino-esp32"
    echo "       -D     Debug level to be set to ESP-IDF. One of default,none,error,warning,info,debug or verbose"
    echo "       -c     Set the arduino-esp32 folder to copy the result to. ex. '$HOME/Arduino/hardware/espressif/esp32'"
    echo "       -t     Set the build target(chip) ex. 'esp32s3' or select multiple targets(chips) by separating them with comma ex. 'esp32,esp32s3,esp32c3'"
    echo "       -b     Set the build type. ex. 'build' to build the project and prepare for uploading to a board"
    echo "       -f     Force a clean build, ignoring the keep-build stamp"
    echo "       ...    Specify additional configs to be applied. ex. 'qio 80m' to compile for QIO Flash@80MHz. Requires -b"
    exit 1
}

function hash_stream() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum | awk '{print $1}'
    else
        cksum | awk '{print $1}'
    fi
}

function hash_file() {
    if [ -f "$1" ]; then
        hash_stream < "$1"
    else
        echo missing
    fi
}

# The stamp describes what build/ currently belongs to. It must live outside
# out/ (wiped at the start of every full build) and outside build/ (wiped by the
# clean path below), and it is only written after a successful build so a failed
# run can never be reused.
BUILD_STAMP_FILE="${AR_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)}/.build_stamp"

# Identity of the tree: which target and which defconfig set produced it.
#
# Deliberately *not* part of it: ESP-IDF/Arduino revisions, dependencies.lock,
# this script. Those change whenever you edit a source file, and throwing the
# tree away for them is what made the previous version useless. Ninja tracks
# per-object dependencies and command lines, so a source or toolchain update is
# rebuilt incrementally, and copy-libs.sh publishes the archives referenced by
# the *current* link line (build/CMakeFiles/arduino-lib-builder.elf.dir/link.txt),
# so a component that left the build can never leak a stale archive into the
# published libs. Set -f or AR_FORCE_CLEAN=1 to force a pristine tree.
function build_inputs_stamp() {
    local target="$1"
    local configs="$2"
    local config_hash=""
    local conf

    for conf in $(echo "$configs" | tr ';' ' '); do
        config_hash="$config_hash$(hash_file "$conf")"
    done

    printf '%s\n' \
        "target=$target" \
        "configs=$configs" \
        "config_hash=$config_hash"
}

# Prepare build/ for one idf.py task.
#
#  * same target and same configs      -> keep build/ and sdkconfig, nothing to do
#  * same target, different configs    -> keep build/, drop sdkconfig so the
#                                         defconfigs are applied to a clean
#                                         config; ninja rebuilds what changed
#  * different target, -f, AR_KEEP_BUILD=0, or a previous failure -> clean tree
#
# Returns 0 when the existing tree was kept untouched.
function prepare_build_dir() {
    local target="$1"
    local configs="$2"
    local stamp
    local previous_target=""

    stamp=$(build_inputs_stamp "$target" "$configs")

    if [ "$KEEP_BUILD" = "1" ] && [ "$FORCE_CLEAN" != "1" ] && [ -f "$BUILD_STAMP_FILE" ] && [ "$(cat "$BUILD_STAMP_FILE")" = "$stamp" ]; then
        echo "* Keeping build directory (same target and configs: $target)"
        return 0
    fi

    if [ -f "$BUILD_STAMP_FILE" ]; then
        previous_target=$(sed -n 's/^target=//p' "$BUILD_STAMP_FILE")
    fi

    if [ "$KEEP_BUILD" != "1" ] || [ "$FORCE_CLEAN" = "1" ] || [ "$previous_target" != "$target" ]; then
        rm -rf build sdkconfig
        echo "* Cleaning build directory ($target)"
    else
        rm -f sdkconfig
        echo "* Reconfiguring build directory ($target: $configs)"
    fi

    rm -f "$BUILD_STAMP_FILE"
    return 1
}

# Mark build/ reusable. Called only after the task that produced it succeeded.
function mark_build_dir_ready() {
    build_inputs_stamp "$1" "$2" > "$BUILD_STAMP_FILE"
}

while getopts ":A:I:i:c:t:b:D:sdef" opt; do
    case ${opt} in
        s )
            SKIP_ENV=1
            ;;
        f )
            FORCE_CLEAN=1
            ;;
        n )
            CCACHE_ENABLE=0
            ;;
        d )
            DEPLOY_OUT=1
            ;;
        e )
            ARCHIVE_OUT=1
            ;;
        c )
            export ESP32_ARDUINO="$OPTARG"
            COPY_OUT=1
            ;;
        A )
            export AR_SOURCE_BRANCH="$OPTARG"
            ;;
        I )
            export IDF_BRANCH="$OPTARG"
            ;;
        i )
            export IDF_COMMIT="$OPTARG"
            ;;
        D )
            BUILD_DEBUG="$OPTARG"
            ;;
        t )
            IFS=',' read -ra TARGET <<< "$OPTARG"
            ;;
        b )
            b=$OPTARG
            if [ "$b" != "build" ] && 
               [ "$b" != "menuconfig" ] && 
               [ "$b" != "reconfigure" ] && 
               [ "$b" != "idf-libs" ] && 
               [ "$b" != "copy-bootloader" ] && 
               [ "$b" != "mem-variant" ] && 
               [ "$b" != "hosted" ] && 
               [ "$b" != "srmodels_bin" ]; then
                print_help
            fi
            BUILD_TYPE="$b"
            ;;
        \? )
            echo "Invalid option: -$OPTARG" 1>&2
            print_help
            ;;
        : )
            echo "Invalid option: -$OPTARG requires an argument" 1>&2
            print_help
            ;;
    esac
done
shift $((OPTIND -1))
CONFIGS=$@

export IDF_CCACHE_ENABLE=$CCACHE_ENABLE

# C5 only: after the published idf-libs tree exists, rebuild Matter with the
# harvest recipe and copy libespressif__esp_matter.<suffix>.a into the same folder.
# $3 is the primary SDKCONFIG_DEFAULTS list; only defconfig.$CHIP_VARIANT is swapped.
function harvest_matter_libs() {
    local target_json="$1"
    local target="$2"
    local primary_configs="$3"
    local harvest_json
    harvest_json=$(echo "$target_json" | jq -c '.matter_harvest // empty')
    if [ -z "$harvest_json" ] || [ "$harvest_json" = "null" ]; then
        return 0
    fi

    local harvest_defconfig harvest_suffix primary_suffix
    harvest_defconfig=$(echo "$harvest_json" | jq -r '.defconfig')
    harvest_suffix=$(echo "$harvest_json" | jq -r '.matter_lib_suffix')
    primary_suffix=$(echo "$target_json" | jq -r '.matter_lib_suffix // empty')
    if [ -z "$harvest_defconfig" ] || [ "$harvest_defconfig" = "null" ] || \
       [ -z "$harvest_suffix" ] || [ "$harvest_suffix" = "null" ] || \
       [ -z "$primary_suffix" ] || [ -z "$primary_configs" ]; then
        echo "ERROR: matter_harvest requires defconfig, suffixes, and the primary config list"
        exit 1
    fi
    if [ ! -f "configs/defconfig.$harvest_defconfig" ]; then
        echo "ERROR: matter_harvest defconfig not found: configs/defconfig.$harvest_defconfig"
        exit 1
    fi
    if [ ! -d "$AR_TOOLS/esp32-arduino-libs/$CHIP_VARIANT/lib" ]; then
        echo "ERROR: matter harvest needs $AR_TOOLS/esp32-arduino-libs/$CHIP_VARIANT/lib"
        exit 1
    fi

    local libdir="$AR_TOOLS/esp32-arduino-libs/$CHIP_VARIANT/lib"
    local primary_a="$libdir/libespressif__esp_matter.${primary_suffix}.a"
    local harvest_a="$libdir/libespressif__esp_matter.${harvest_suffix}.a"
    if [ ! -f "$primary_a" ]; then
        echo "WARNING: Primary Matter library not found. Probably not included in the build"
        return 0
    fi

    local harvest_configs="" part replaced=0
    local IFS=';'
    for part in $primary_configs; do
        if [ "$part" = "configs/defconfig.$CHIP_VARIANT" ]; then
            part="configs/defconfig.$harvest_defconfig"
            replaced=$((replaced + 1))
        fi
        if [ -n "$harvest_configs" ]; then
            harvest_configs="$harvest_configs;$part"
        else
            harvest_configs="$part"
        fi
    done
    unset IFS
    if [ "$replaced" -ne 1 ]; then
        echo "ERROR: matter harvest expected configs/defconfig.$CHIP_VARIANT in: $primary_configs"
        exit 1
    fi

    echo "* Harvest Matter ($harvest_suffix) from configs/defconfig.$harvest_defconfig"
    echo "* Harvest configs: $harvest_configs"
    export HARVEST_ONLY=matter
    export MATTER_LIB_SUFFIX="$harvest_suffix"
    # A harvest publishes an archive built with a different Matter
    # configuration, so it must not inherit the archive from the previous pass.
    rm -rf build sdkconfig
    rm -f "$BUILD_STAMP_FILE"
    idf.py -DIDF_TARGET="$target" -DSDKCONFIG_DEFAULTS="$harvest_configs" idf-libs
    local rc=$?
    unset HARVEST_ONLY
    export MATTER_LIB_SUFFIX="$primary_suffix"
    if [ $rc -ne 0 ]; then
        exit 1
    fi
    mark_build_dir_ready "$target" "$harvest_configs"

    if [ ! -f "$primary_a" ] || [ ! -f "$harvest_a" ]; then
        echo "ERROR: $CHIP_VARIANT Matter harvest must leave both archives:"
        echo "       $primary_a"
        echo "       $harvest_a"
        exit 1
    fi
}

# Low-RAM Matter targets (builds.json bt_matter_harvest): second idf-libs pass publishes
# libbt.matter.a next to libbt.a. Recipe: configs/defconfig.bt_matter_chipoble appended to primary sdkconfig.
function export_bt_matter_flags() {
    local target_json="$1"
    if [ "$(echo "$target_json" | jq -r '.bt_matter_harvest // false')" = "true" ]; then
        export BT_MATTER_LIB_SUFFIX=matter
    else
        export BT_MATTER_LIB_SUFFIX=
    fi
}

function harvest_bt_matter_libs() {
    local target_json="$1"
    local target="$2"
    local primary_configs="$3"

    if [ "$(echo "$target_json" | jq -r '.bt_matter_harvest // false')" != "true" ]; then
        return 0
    fi
    if [ -z "$primary_configs" ]; then
        echo "ERROR: bt_matter_harvest needs the primary sdkconfig list"
        exit 1
    fi
    if [ ! -f "configs/defconfig.bt_matter_chipoble" ]; then
        echo "ERROR: missing configs/defconfig.bt_matter_chipoble"
        exit 1
    fi
    if [ ! -d "$AR_TOOLS/esp32-arduino-libs/$CHIP_VARIANT/lib" ]; then
        echo "ERROR: bt matter harvest needs $AR_TOOLS/esp32-arduino-libs/$CHIP_VARIANT/lib"
        exit 1
    fi

    local libdir="$AR_TOOLS/esp32-arduino-libs/$CHIP_VARIANT/lib"
    local default_a="$libdir/libbt.a"
    local harvest_a="$libdir/libbt.matter.a"
    if [ ! -f "$default_a" ]; then
        echo "WARNING: Primary libbt.a not found; skipping bt matter harvest"
        return 0
    fi

    local harvest_configs="$primary_configs;configs/defconfig.bt_matter_chipoble"

    echo "* Harvest libbt.matter.a"
    echo "* Harvest configs: $harvest_configs"
    export HARVEST_ONLY=bt
    export BT_MATTER_LIB_SUFFIX=matter
    rm -rf build sdkconfig
    idf.py -DIDF_TARGET="$target" -DSDKCONFIG_DEFAULTS="$harvest_configs" idf-libs
    local rc=$?
    unset HARVEST_ONLY
    if [ $rc -ne 0 ]; then
        exit 1
    fi

    if [ ! -f "$default_a" ] || [ ! -f "$harvest_a" ]; then
        echo "ERROR: $CHIP_VARIANT BT matter harvest must leave both archives:"
        echo "       $default_a"
        echo "       $harvest_a"
        exit 1
    fi
}

# Output the TARGET array
echo "TARGET(s): ${TARGET[@]}"

mkdir -p dist

if [ $SKIP_ENV -eq 0 ]; then
    echo "* Installing/Updating ESP-IDF and all components..."
    # update components from git
    ./tools/update-components.sh
    if [ $? -ne 0 ]; then exit 1; fi

    # install arduino component
    ./tools/install-arduino.sh
    if [ $? -ne 0 ]; then exit 1; fi

    # install esp-idf
    source ./tools/install-esp-idf.sh
    if [ $? -ne 0 ]; then exit 1; fi
else
    # $IDF_PATH/install.sh
    # source $IDF_PATH/export.sh
    source ./tools/config.sh
fi

# Fixes we cannot wait for upstream on, see patches/idf/README.md.
# Skip patches already present in the tree (--reverse --check works even on
# shallow clones or when base blobs are absent), and use --3way for new/drifted
# ones. Fail loudly on conflict: silently continuing would build (and validate)
# a mix of patched and pristine sources.
for patch in "$AR_PATCHES"/idf/*.diff; do
    [ -e "$patch" ] || continue
    if git -C "$IDF_PATH" apply --reverse --check -q "$patch" 2>/dev/null; then
        echo "Skipping $(basename "$patch"), already applied in $IDF_PATH..."
        continue
    fi
    echo "Applying $(basename "$patch") to $IDF_PATH..."
    if ! git -C "$IDF_PATH" apply --3way "$patch"; then
        echo "ERROR: IDF patch $(basename "$patch") does not apply cleanly (check for conflict markers in $IDF_PATH); resolve them before building."
        exit 1
    fi
done

NIMBLE_SUBMODULE_PATH="$IDF_PATH/components/bt/host/nimble/nimble"
if [ -d "$NIMBLE_SUBMODULE_PATH" ]; then
    for patch in "$AR_PATCHES"/nimble/*.diff; do
        [ -e "$patch" ] || continue
        if git -C "$NIMBLE_SUBMODULE_PATH" apply --reverse --check -q "$patch" 2>/dev/null; then
            echo "Skipping $(basename "$patch"), already applied in $NIMBLE_SUBMODULE_PATH..."
            continue
        fi
        echo "Applying $(basename "$patch") to $NIMBLE_SUBMODULE_PATH..."
        if ! git -C "$NIMBLE_SUBMODULE_PATH" apply --3way "$patch"; then
            echo "ERROR: NimBLE patch $(basename "$patch") does not apply cleanly (check for conflict markers in $NIMBLE_SUBMODULE_PATH); resolve them before building."
            exit 1
        fi
    done
fi

# Normalise paths for ccache so entries survive build-directory wipes and
# differently-named checkouts. Target/config differences still produce
# different preprocessed input, so ccache never shares incompatible objects.
export CCACHE_BASEDIR="${CCACHE_BASEDIR:-$AR_ROOT}"
export CCACHE_NOHASHDIR="${CCACHE_NOHASHDIR:-1}"
if [ "$BUILD_TYPE" != "all" ]; then
    if [ "$TARGET" = "all" ]; then
        echo "ERROR: You need to specify target for non-default builds"
        print_help
    fi

    if [ "$BUILD_TYPE" == "hosted" ]; then
        ./tools/build-hosted.sh
        exit $?
    fi

    # Target Features Configs
    for target_json in `jq -c '.targets[]' configs/builds.json`; do
        target=$(echo "$target_json" | jq -c '.target' | tr -d '"')
        export CHIP_VARIANT=$(echo "$target_json" | jq -c '.chip_variant // "'$target'"' | tr -d '"')

        # Check if $CHIP_VARIANT is in the $TARGET array
        target_in_array=false
        for item in "${TARGET[@]}"; do
            if [ "$item" = "$CHIP_VARIANT" ]; then
                target_in_array=true
                break
            fi
        done

        if [ "$target_in_array" = false ]; then
            # Skip building for targets that are not in the $TARGET array
            continue
        fi

        export MATTER_LIB_SUFFIX=$(echo "$target_json" | jq -r '.matter_lib_suffix // empty')
        export_bt_matter_flags "$target_json"

        configs="configs/defconfig.common;configs/defconfig.$CHIP_VARIANT"
        for defconf in `echo "$target_json" | jq -c '.features[]' | tr -d '"'`; do
            configs="$configs;configs/defconfig.$defconf"
        done

        echo "* Building for target: '$target', variant: '$CHIP_VARIANT'"

        # Configs From Arguments
        for conf in $CONFIGS; do
            configs="$configs;configs/defconfig.$conf"
        done
        configs="$configs;configs/defconfig.debug_$BUILD_DEBUG"

        echo "idf.py -DIDF_TARGET=\"$target\" -DSDKCONFIG_DEFAULTS=\"$configs\" $BUILD_TYPE"
        prepare_build_dir "$target" "$configs"
        idf.py -DIDF_TARGET="$target" -DSDKCONFIG_DEFAULTS="$configs" $BUILD_TYPE
        if [ $? -ne 0 ]; then exit 1; fi
        mark_build_dir_ready "$target" "$configs"

        if [ "$BUILD_TYPE" == "idf-libs" ]; then
            harvest_matter_libs "$target_json" "$target" "$configs"
            harvest_bt_matter_libs "$target_json" "$target" "$configs"
        fi

        if [ "$BUILD_TYPE" == "srmodels_bin" ]; then
            AR_SDK="$AR_TOOLS/esp32-arduino-libs/$CHIP_VARIANT"
            if [ -f "build/srmodels/srmodels.bin" ]; then
                echo "$AR_SDK/esp_sr"
                mkdir -p "$AR_SDK/esp_sr"
                cp -f "build/srmodels/srmodels.bin" "$AR_SDK/esp_sr/"
                cp -f "partitions.csv" "$AR_SDK/esp_sr/"
            fi
        fi
    done
    exit 0
fi

rm -rf build sdkconfig out
rm -f "$BUILD_STAMP_FILE"
mkdir -p "$AR_TOOLS/esp32-arduino-libs"

#targets_count=`jq -c '.targets[] | length' configs/builds.json`
for target_json in `jq -c '.targets[]' configs/builds.json`; do
    target=$(echo "$target_json" | jq -c '.target' | tr -d '"')
    export CHIP_VARIANT=$(echo "$target_json" | jq -c '.chip_variant // "'$target'"' | tr -d '"')
    target_skip=$(echo "$target_json" | jq -c '.skip // 0')

    # Check if $CHIP_VARIANT is in the $TARGET array if not "all"
    if [ "$TARGET" != "all" ]; then
        target_in_array=false
        for item in "${TARGET[@]}"; do
            if [ "$item" = "$CHIP_VARIANT" ]; then
                target_in_array=true
                break
            fi
        done

        # If $CHIP_VARIANT is not in the $TARGET array, skip processing
        if [ "$target_in_array" = false ]; then
            echo "* Skipping Target: $CHIP_VARIANT"
            continue
        fi
    fi

    # Skip chips that should not be a part of the final libs
    # WARNING!!! this logic needs to be updated when cron builds are split into jobs
    if [ "$TARGET" = "all" ] && [ $target_skip -eq 1 ]; then
        echo "* Skipping Target: $CHIP_VARIANT"
        continue
    fi

    export MATTER_LIB_SUFFIX=$(echo "$target_json" | jq -r '.matter_lib_suffix // empty')
    export_bt_matter_flags "$target_json"

    echo "* Target: '$target', Variant: '$CHIP_VARIANT'"

    # Build Main Configs List
    main_configs="configs/defconfig.common;configs/defconfig.$CHIP_VARIANT"
    for defconf in `echo "$target_json" | jq -c '.features[]' | tr -d '"'`; do
        main_configs="$main_configs;configs/defconfig.$defconf"
    done

    # Build IDF Libs
    idf_libs_configs="$main_configs"
    for defconf in `echo "$target_json" | jq -c '.idf_libs[]' | tr -d '"'`; do
        idf_libs_configs="$idf_libs_configs;configs/defconfig.$defconf"
    done
    main_configs="$main_configs;configs/defconfig.debug_$BUILD_DEBUG"
    idf_libs_configs="$idf_libs_configs;configs/defconfig.debug_$BUILD_DEBUG"

    echo "* Build IDF-Libs: $idf_libs_configs"
    prepare_build_dir "$target" "$idf_libs_configs"
    idf.py -DIDF_TARGET="$target" -DSDKCONFIG_DEFAULTS="$idf_libs_configs" idf-libs
    if [ $? -ne 0 ]; then exit 1; fi
    mark_build_dir_ready "$target" "$idf_libs_configs"

    harvest_matter_libs "$target_json" "$target" "$idf_libs_configs"
    harvest_bt_matter_libs "$target_json" "$target" "$idf_libs_configs"

    # Build ESP-Hosted slave firmwares
    if [ "$CHIP_VARIANT" == "esp32p4" ]; then
        ./tools/build-hosted.sh
    fi

    # Build ESP-SR Models
    # if [ "$target" == "esp32s3" ] || [ "$target" == "esp32p4" ]; then
    #     idf.py -DIDF_TARGET="$target" -DSDKCONFIG_DEFAULTS="$idf_libs_configs" srmodels_bin
    #     if [ $? -ne 0 ]; then exit 1; fi
    #     AR_SDK="$AR_TOOLS/esp32-arduino-libs/$CHIP_VARIANT"
    #     # sr model.bin
    #     if [ -f "build/srmodels/srmodels.bin" ]; then
    #         echo "$AR_SDK/esp_sr"
    #         mkdir -p "$AR_SDK/esp_sr"
    #         cp -f "build/srmodels/srmodels.bin" "$AR_SDK/esp_sr/"
    #         cp -f "partitions.csv" "$AR_SDK/esp_sr/"
    #     fi
    # fi

    # Build Bootloaders
    for boot_conf in `echo "$target_json" | jq -c '.bootloaders[]'`; do
        bootloader_configs="$main_configs"
        for defconf in `echo "$boot_conf" | jq -c '.[]' | tr -d '"'`; do
            bootloader_configs="$bootloader_configs;configs/defconfig.$defconf";
        done

        echo "* Build BootLoader: $bootloader_configs"
        prepare_build_dir "$target" "$bootloader_configs"
        idf.py -DIDF_TARGET="$target" -DSDKCONFIG_DEFAULTS="$bootloader_configs" copy-bootloader
        if [ $? -ne 0 ]; then exit 1; fi
        mark_build_dir_ready "$target" "$bootloader_configs"
    done

    # Build Memory Variants
    for mem_conf in `echo "$target_json" | jq -c '.mem_variants[]'`; do
        mem_configs="$main_configs"
        for defconf in `echo "$mem_conf" | jq -c '.[]' | tr -d '"'`; do
            mem_configs="$mem_configs;configs/defconfig.$defconf";
        done

        echo "* Build Memory Variant: $mem_configs"
        prepare_build_dir "$target" "$mem_configs"
        idf.py -DIDF_TARGET="$target" -DSDKCONFIG_DEFAULTS="$mem_configs" mem-variant
        if [ $? -ne 0 ]; then exit 1; fi
        mark_build_dir_ready "$target" "$mem_configs"
    done
done

#
# Add components version info
#
rm -rf "$AR_TOOLS/esp32-arduino-libs/versions.txt"
# The lib-builder version
component_version="lib-builder: "$(git -C "$AR_ROOT" symbolic-ref --short HEAD || git -C "$AR_ROOT" tag --points-at HEAD)" "$(git -C "$AR_ROOT" rev-parse --short HEAD)
echo $component_version >> "$AR_TOOLS/esp32-arduino-libs/versions.txt"
# ESP-IDF version
component_version="esp-idf: "$(git -C "$IDF_PATH" symbolic-ref --short HEAD || git -C "$IDF_PATH" tag --points-at HEAD)" "$(git -C "$IDF_PATH" rev-parse --short HEAD)
echo $component_version >> "$AR_TOOLS/esp32-arduino-libs/versions.txt"
# components version
for component in `ls "$AR_COMPS"`; do
    if [ -d "$AR_COMPS/$component/.git" ]; then
        component_version="$component: "$(git -C "$AR_COMPS/$component" symbolic-ref --short HEAD || git -C "$AR_COMPS/$component" tag --points-at HEAD)" "$(git -C "$AR_COMPS/$component" rev-parse --short HEAD)
        echo $component_version >> "$AR_TOOLS/esp32-arduino-libs/versions.txt"
    fi
done
# TinyUSB version
component_version="tinyusb: "$(git -C "$AR_COMPS/arduino_tinyusb/tinyusb" symbolic-ref --short HEAD || git -C "$AR_COMPS/arduino_tinyusb/tinyusb" tag --points-at HEAD)" "$(git -C "$AR_COMPS/arduino_tinyusb/tinyusb" rev-parse --short HEAD)
echo $component_version >> "$AR_TOOLS/esp32-arduino-libs/versions.txt"
# managed components version
for component in `ls "$AR_MANAGED_COMPS"`; do
    if [ -d "$AR_MANAGED_COMPS/$component/.git" ]; then
        component_version="$component: "$(git -C "$AR_MANAGED_COMPS/$component" symbolic-ref --short HEAD || git -C "$AR_MANAGED_COMPS/$component" tag --points-at HEAD)" "$(git -C "$AR_MANAGED_COMPS/$component" rev-parse --short HEAD)
        echo $component_version >> "$AR_TOOLS/esp32-arduino-libs/versions.txt"
    elif [ -f "$AR_MANAGED_COMPS/$component/idf_component.yml" ]; then
        component_version="$component: "$(cat "$AR_MANAGED_COMPS/$component/idf_component.yml" | grep "^version: " | cut -d ' ' -f 2)
        echo $component_version >> "$AR_TOOLS/esp32-arduino-libs/versions.txt"
    fi
done

# update package_esp32_index.template.json
if [ "$BUILD_TYPE" = "all" ]; then
    echo "* Generating package_esp32_index.template.json..."
    python3 ./tools/gen_tools_json.py -i "$IDF_PATH" -j "$AR_COMPS/arduino/package/package_esp32_index.template.json" -o "$AR_OUT/"
    python3 ./tools/gen_tools_json.py -i "$IDF_PATH" -o "$TOOLS_JSON_OUT/"
    if [ $? -ne 0 ]; then exit 1; fi
fi

# Generate pioarduino manifest file
if [ "$BUILD_TYPE" = "all" ]; then
    echo "* Generating pioarduino manifest file..."
    pushd $IDF_PATH
    ibr=$(git describe --all 2>/dev/null)
    ic=$(git -C "$IDF_PATH" rev-parse --short HEAD)
    popd
    python3 ./tools/gen_pioarduino_manifest.py -o "$TOOLS_JSON_OUT/" -s "$ibr" -c "$ic"
    if [ $? -ne 0 ]; then exit 1; fi
fi

# copy everything to arduino-esp32 installation
if [ $COPY_OUT -eq 1 ] && [ -d "$ESP32_ARDUINO" ]; then
    echo "* Copying to Arduino..."
    ./tools/copy-to-arduino.sh
    if [ $? -ne 0 ]; then exit 1; fi
fi

# push changes to esp32-arduino-libs and create pull request into arduino-esp32
if [ $DEPLOY_OUT -eq 1 ]; then
    echo "* Pushing to Arduino..."
    ./tools/push-to-arduino.sh
    if [ $? -ne 0 ]; then exit 1; fi
fi

# archive the build
if [ $ARCHIVE_OUT -eq 1 ]; then
    echo "* Archiving build..."
    ./tools/archive-build.sh "$TARGET"
    if [ $? -ne 0 ]; then exit 1; fi
fi
