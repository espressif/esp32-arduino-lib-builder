#!/bin/bash
# Publish the LP-core runtime for the chip variant copy-libs.sh just harvested.
#
# Reads the coprocessor sources from $IDF_PATH (IDF 6.1.1) and writes:
#   $AR_SDK/ld/lp_core_riscv.ld
#   $AR_SDK/lib/libulp_lp_core.a
#   $AR_SDK/include/ulp/lp_core/lp_core/include/*.h
#
# The archive is an LP image, so it stays out of flags/ld_libs. The LP headers
# stay out of flags/includes; the IDE hook passes that directory with -I.
# Chips without CONFIG_ULP_COPROC_TYPE_LP_CORE write nothing and exit 0.

set -eu

if [ -z "${AR_SDK:-}" ] || [ -z "${IDF_PATH:-}" ] || [ -z "${IDF_TARGET:-}" ] || [ -z "${MEMCONF:-}" ] || [ -z "${CHIP_VARIANT:-}" ]; then
	echo "ERROR: build-lp-core.sh requires AR_SDK, IDF_PATH, IDF_TARGET, MEMCONF, and CHIP_VARIANT" >&2
	exit 1
fi

SDKCONFIG="$AR_SDK/$MEMCONF/include/sdkconfig.h"
if [ ! -f "$SDKCONFIG" ]; then
	echo "ERROR: sdkconfig.h is missing: $SDKCONFIG" >&2
	exit 1
fi

config_enabled() {
	local line value
	line=$(grep -E "^#define[[:space:]]+$1([[:space:]]|$)" "$SDKCONFIG" | head -n 1 || true)
	[ -n "$line" ] || return 1
	value=$(printf '%s\n' "$line" | awk '{print $3}')
	[ "$value" != "0" ]
}

if ! config_enabled CONFIG_ULP_COPROC_TYPE_LP_CORE; then
	echo "LP core runtime: $CHIP_VARIANT has no LP core"
	exit 0
fi

LP_ROOT="$IDF_PATH/components/ulp/lp_core"
if [ ! -d "$LP_ROOT/lp_core" ]; then
	echo "ERROR: LP core sources are missing: $LP_ROOT" >&2
	exit 1
fi
if [ ! -f "$AR_SDK/flags/includes" ]; then
	echo "ERROR: harvested includes are missing: $AR_SDK/flags/includes" >&2
	exit 1
fi

normalize() {
	if command -v cygpath >/dev/null 2>&1; then
		cygpath -m "$1"
	else
		printf '%s\n' "${1//\\//}"
	fi
}

find_gcc() {
	if [ -n "${RISCV_GCC:-}" ]; then
		if [ -x "$RISCV_GCC" ]; then
			printf '%s\n' "$RISCV_GCC"
			return 0
		fi
		echo "ERROR: RISCV_GCC is not a compiler: $RISCV_GCC" >&2
		return 1
	fi
	local name="${TOOLCHAIN:-riscv32-esp-elf}-gcc"
	if command -v "$name" >/dev/null 2>&1; then
		command -v "$name"
		return 0
	fi
	echo "ERROR: $name was not found. Export the ESP-IDF environment or set RISCV_GCC." >&2
	return 1
}

GCC=$(find_gcc)
GCC_BASE="${GCC%.exe}"
TOOL_PREFIX="${GCC_BASE%gcc}"
if [ -x "${TOOL_PREFIX}gcc-ar" ] || command -v "${TOOL_PREFIX}gcc-ar" >/dev/null 2>&1; then
	AR="${TOOL_PREFIX}gcc-ar"
elif [ -x "${TOOL_PREFIX}ar" ] || command -v "${TOOL_PREFIX}ar" >/dev/null 2>&1; then
	AR="${TOOL_PREFIX}ar"
else
	echo "ERROR: riscv archive tool was not found next to $GCC" >&2
	exit 1
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
INC_RSP="$WORK/includes.rsp"
: > "$INC_RSP"

add_I() {
	local dir
	[ -d "$1" ] || return 0
	dir=$(normalize "$1")
	# Bash 3.2 has no associative arrays. Match the response line exactly.
	if grep -Fqx -e "-I\"$dir\"" "$INC_RSP"; then
		return 0
	fi
	printf -- '-I"%s"\n' "$dir" >> "$INC_RSP"
}

add_I "$AR_SDK/$MEMCONF/include"
add_I "$IDF_PATH/components/esp_system/ld"
add_I "$IDF_PATH/components/esp_system/ld/$IDF_TARGET"
add_I "$LP_ROOT/lp_core/include"
add_I "$LP_ROOT/shared/include"

prev=""
while read -r token; do
	if [ "$prev" = "-iwithprefixbefore" ]; then
		add_I "$AR_SDK/include/$token"
	fi
	prev="$token"
done < <(tr ' ' '\n' < "$AR_SDK/flags/includes")

sources=(
	"$LP_ROOT/lp_core/start.S"
	"$LP_ROOT/lp_core/vector.S"
	"$LP_ROOT/lp_core/port/$IDF_TARGET/vector_table.S"
	"$LP_ROOT/shared/ulp_lp_core_memory_shared.c"
	"$LP_ROOT/shared/ulp_lp_core_lp_timer_shared.c"
	"$LP_ROOT/lp_core/lp_core_startup.c"
	"$LP_ROOT/lp_core/lp_core_pmp.c"
	"$LP_ROOT/lp_core/lp_core_utils.c"
	"$LP_ROOT/lp_core/lp_core_print.c"
	"$LP_ROOT/lp_core/lp_core_panic.c"
	"$LP_ROOT/lp_core/lp_core_interrupt.c"
	"$LP_ROOT/lp_core/lp_core_ubsan.c"
	"$LP_ROOT/lp_core/lp_core_mailbox.c"
	"$LP_ROOT/shared/ulp_lp_core_lp_adc_shared.c"
	"$LP_ROOT/shared/ulp_lp_core_lp_vad_shared.c"
	"$LP_ROOT/shared/ulp_lp_core_critical_section_shared.c"
)
if config_enabled CONFIG_SOC_LP_CORE_SUPPORT_I2C; then
	sources+=("$LP_ROOT/lp_core/lp_core_i2c.c")
fi
if config_enabled CONFIG_SOC_LP_SPI_SUPPORTED; then
	sources+=("$LP_ROOT/lp_core/lp_core_spi.c")
fi
if config_enabled CONFIG_SOC_ULP_LP_UART_SUPPORTED; then
	sources+=(
		"$LP_ROOT/shared/ulp_lp_core_lp_uart_shared.c"
		"$IDF_PATH/components/esp_driver_uart/src/uart_wakeup.c"
		"$IDF_PATH/components/esp_hal_uart/uart_hal_iram.c"
		"$IDF_PATH/components/esp_hal_uart/uart_hal.c"
		"$LP_ROOT/lp_core/lp_core_uart.c"
	)
fi
if config_enabled CONFIG_SOC_LP_MAILBOX_SUPPORTED; then
	sources+=("$LP_ROOT/lp_core/port/lp_core_mailbox_impl_hw.c")
else
	sources+=("$LP_ROOT/lp_core/port/lp_core_mailbox_impl_sw.c")
fi
if config_enabled CONFIG_SOC_TOUCH_SENSOR_SUPPORTED; then
	sources+=("$LP_ROOT/lp_core/lp_core_touch.c")
fi

missing=0
for src in "${sources[@]}"; do
	if [ ! -f "$src" ]; then
		echo "ERROR: LP runtime file is missing: $src" >&2
		missing=1
	fi
done
if [ "$missing" -ne 0 ]; then
	exit 1
fi

CFLAGS=(
	-Os
	-ggdb
	-march=rv32imac_zicsr_zifencei_zaamo_zalrsc
	-mdiv
	-fdata-sections
	-ffunction-sections
	-DIS_ULP_COCPU
)

echo "LP core runtime: compiling ${#sources[@]} files for $CHIP_VARIANT"
objs=()
for src in "${sources[@]}"; do
	base=$(basename "$src")
	obj="$WORK/$base.obj"
	lang="c"
	case "$src" in
		*.S|*.s) lang="assembler-with-cpp" ;;
	esac
	{
		printf '%s\n' "-x" "$lang" "-c"
		printf '%s\n' "${CFLAGS[@]}"
		cat "$INC_RSP"
		printf '"%s"\n' "$(normalize "$src")"
		printf '%s\n' "-o"
		printf '"%s"\n' "$(normalize "$obj")"
	} > "$WORK/compile.rsp"
	"$GCC" "@$(normalize "$WORK/compile.rsp")"
	objs+=("$obj")
done

norm_objs=()
for obj in "${objs[@]}"; do
	norm_objs+=("$(normalize "$obj")")
done
"$AR" rcs "$(normalize "$WORK/libulp_lp_core.a")" "${norm_objs[@]}"

{
	printf '%s\n' "-D__ASSEMBLER__" "-E" "-P" "-xc" "-o"
	printf '"%s"\n' "$(normalize "$WORK/lp_core_riscv.ld")"
	cat "$INC_RSP"
	printf '"%s"\n' "$(normalize "$IDF_PATH/components/ulp/ld/lp_core_riscv.ld")"
} > "$WORK/ld.rsp"
"$GCC" "@$(normalize "$WORK/ld.rsp")"

mkdir -p "$AR_SDK/ld" "$AR_SDK/lib" "$AR_SDK/include/ulp/lp_core/lp_core/include"
cp -f "$WORK/lp_core_riscv.ld" "$AR_SDK/ld/lp_core_riscv.ld"
cp -f "$WORK/libulp_lp_core.a" "$AR_SDK/lib/libulp_lp_core.a"
cp -f "$LP_ROOT/lp_core/include/"*.h "$AR_SDK/include/ulp/lp_core/lp_core/include/"

echo "LP core runtime: $AR_SDK/ld/lp_core_riscv.ld"
echo "LP core runtime: $AR_SDK/lib/libulp_lp_core.a"
echo "LP core runtime: $AR_SDK/include/ulp/lp_core/lp_core/include"
