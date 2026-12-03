#!/bin/bash
# Publish the ULP RISC-V runtime for the chip variant copy-libs.sh just harvested.
#
# Reads the coprocessor sources from $IDF_PATH and writes:
#   $AR_SDK/ld/ulp_riscv.ld
#   $AR_SDK/ld/ulp_<target>.peripherals.ld
#   $AR_SDK/lib/libulp_riscv.a
#   $AR_SDK/include/ulp/ulp_riscv/ulp_core/include/*.h
#   $AR_SDK/include/riscv/*.h
#   $AR_SDK/include/esp_private/interrupt_*.h
#
# The archive is a ULP image, so it stays out of flags/ld_libs. The coprocessor
# headers stay out of flags/includes; the IDE hook passes that directory with -I.
# The peripherals script is copied under a ulp_ name so it does not replace the
# SoC peripherals script already harvested into ld/.
# Chips without CONFIG_ULP_COPROC_TYPE_RISCV write nothing and exit 0.

set -eu

if [ -z "${AR_SDK:-}" ] || [ -z "${IDF_PATH:-}" ] || [ -z "${IDF_TARGET:-}" ] || [ -z "${MEMCONF:-}" ] || [ -z "${CHIP_VARIANT:-}" ]; then
	echo "ERROR: build-ulp-riscv.sh requires AR_SDK, IDF_PATH, IDF_TARGET, MEMCONF, and CHIP_VARIANT" >&2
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

if ! config_enabled CONFIG_ULP_COPROC_TYPE_RISCV; then
	echo "ULP RISC-V runtime: $CHIP_VARIANT has no RISC-V ULP"
	exit 0
fi

ULP_ROOT="$IDF_PATH/components/ulp/ulp_riscv"
ULP_LD="$IDF_PATH/components/ulp/ld/ulp_riscv.ld"
ULP_PERIPH="$IDF_PATH/components/ulp/ld/${IDF_TARGET}.peripherals.ld"
if [ ! -d "$ULP_ROOT/ulp_core" ]; then
	echo "ERROR: ULP RISC-V sources are missing: $ULP_ROOT" >&2
	exit 1
fi
if [ ! -f "$ULP_LD" ] || [ ! -f "$ULP_PERIPH" ]; then
	echo "ERROR: ULP RISC-V linker script is missing" >&2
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
	# S2 and S3 export TOOLCHAIN=xtensa-esp32*-elf. This runtime is RISC-V.
	if [ -n "${RISCV_GCC:-}" ]; then
		if [ -x "$RISCV_GCC" ]; then
			printf '%s\n' "$RISCV_GCC"
			return 0
		fi
		echo "ERROR: RISCV_GCC is not a compiler: $RISCV_GCC" >&2
		return 1
	fi
	local name="riscv32-esp-elf-gcc"
	if command -v "$name" >/dev/null 2>&1; then
		command -v "$name"
		return 0
	fi
	local bundled
	bundled=$(find "${IDF_TOOLS_PATH:-$HOME/.espressif}/tools/riscv32-esp-elf" -type f -name "$name" 2>/dev/null | sort | tail -n 1)
	if [ -n "$bundled" ] && [ -x "$bundled" ]; then
		printf '%s\n' "$bundled"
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
add_I "$IDF_PATH/components/riscv/include"
add_I "$ULP_ROOT/ulp_core/include"
add_I "$ULP_ROOT/shared/include"

prev=""
while read -r token; do
	if [ "$prev" = "-iwithprefixbefore" ]; then
		add_I "$AR_SDK/include/$token"
	fi
	prev="$token"
done < <(tr ' ' '\n' < "$AR_SDK/flags/includes")

sources=(
	"$ULP_ROOT/ulp_core/ulp_riscv_vectors.S"
	"$ULP_ROOT/ulp_core/start.S"
	"$ULP_ROOT/ulp_core/ulp_riscv_adc.c"
	"$ULP_ROOT/ulp_core/ulp_riscv_lock.c"
	"$ULP_ROOT/ulp_core/ulp_riscv_uart.c"
	"$ULP_ROOT/ulp_core/ulp_riscv_print.c"
	"$ULP_ROOT/ulp_core/ulp_riscv_i2c.c"
	"$ULP_ROOT/ulp_core/ulp_riscv_utils.c"
	"$ULP_ROOT/ulp_core/ulp_riscv_touch.c"
	"$ULP_ROOT/ulp_core/ulp_riscv_gpio.c"
	"$ULP_ROOT/ulp_core/ulp_riscv_interrupt.c"
)

missing=0
for src in "${sources[@]}"; do
	if [ ! -f "$src" ]; then
		echo "ERROR: ULP RISC-V runtime file is missing: $src" >&2
		missing=1
	fi
done
if [ "$missing" -ne 0 ]; then
	exit 1
fi

CFLAGS=(
	-Os
	-ggdb
	-march=rv32imc_zicsr_zifencei
	-mdiv
	-fdata-sections
	-ffunction-sections
	-DIS_ULP_COCPU
	-DULP_RISCV_REGISTER_OPS
)
ASMFLAGS=(
	-Os
	-ggdb
	-march=rv32imc
	-fdata-sections
	-ffunction-sections
	-DIS_ULP_COCPU
	-DULP_RISCV_REGISTER_OPS
)

echo "ULP RISC-V runtime: compiling ${#sources[@]} files for $CHIP_VARIANT"
objs=()
for src in "${sources[@]}"; do
	base=$(basename "$src")
	obj="$WORK/$base.obj"
	lang="c"
	flags=("${CFLAGS[@]}")
	case "$src" in
		*.S|*.s)
			lang="assembler-with-cpp"
			flags=("${ASMFLAGS[@]}")
			;;
	esac
	{
		printf '%s\n' "-x" "$lang" "-c"
		printf '%s\n' "${flags[@]}"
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
"$AR" rcs "$(normalize "$WORK/libulp_riscv.a")" "${norm_objs[@]}"

{
	printf '%s\n' "-D__ASSEMBLER__" "-E" "-P" "-xc" "-o"
	printf '"%s"\n' "$(normalize "$WORK/ulp_riscv.ld")"
	cat "$INC_RSP"
	printf '"%s"\n' "$(normalize "$ULP_LD")"
} > "$WORK/ld.rsp"
"$GCC" "@$(normalize "$WORK/ld.rsp")"

mkdir -p "$AR_SDK/ld" "$AR_SDK/lib" \
	"$AR_SDK/include/ulp/ulp_riscv/ulp_core/include" \
	"$AR_SDK/include/riscv" "$AR_SDK/include/esp_private"
cp -f "$WORK/ulp_riscv.ld" "$AR_SDK/ld/ulp_riscv.ld"
cp -f "$ULP_PERIPH" "$AR_SDK/ld/ulp_${IDF_TARGET}.peripherals.ld"
cp -f "$WORK/libulp_riscv.a" "$AR_SDK/lib/libulp_riscv.a"
cp -f "$ULP_ROOT/ulp_core/include/"*.h "$AR_SDK/include/ulp/ulp_riscv/ulp_core/include/"
cp -f "$IDF_PATH/components/riscv/include/riscv/"*.h "$AR_SDK/include/riscv/"
cp -f "$IDF_PATH/components/riscv/include/esp_private/interrupt_"*.h "$AR_SDK/include/esp_private/"

echo "ULP RISC-V runtime: $AR_SDK/ld/ulp_riscv.ld"
echo "ULP RISC-V runtime: $AR_SDK/ld/ulp_${IDF_TARGET}.peripherals.ld"
echo "ULP RISC-V runtime: $AR_SDK/lib/libulp_riscv.a"
echo "ULP RISC-V runtime: $AR_SDK/include/ulp/ulp_riscv/ulp_core/include"
