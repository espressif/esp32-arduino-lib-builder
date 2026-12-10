import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[1]
WHOLE = "-Wl,--whole-archive"
NO_WHOLE = "-Wl,--no-whole-archive"
ADAPTER = "-lespressif__esp-zigbee-lib"
TRACE = "-lesp_trace"


def _export_fixture_sdk(
    root: Path,
    link_libraries: str,
    target: str = "esp32c6",
    chip_variant: str | None = None,
    zigbee_prebuilts: tuple[str, ...] = (),
) -> Path:
    variant = chip_variant or target
    build = root / "build"
    (build / "config").mkdir(parents=True)
    (root / "tools").symlink_to(ROOT / "tools", target_is_directory=True)
    configs = root / "configs"
    configs.mkdir()
    for name in ("pioarduino_start.txt", "pioarduino_end.txt"):
        (configs / name).symlink_to(ROOT / "configs" / name)
    (configs / "builds.json").write_text('{"mem_variants_files": []}\n')
    (build / "config" / "sdkconfig.h").touch()
    (root / "sdkconfig").touch()
    (root / "dependencies.lock").touch()
    (build / "compile_commands.json").write_text(
        json.dumps(
            [
                {"command": f"cc -Os -Wall -c arduino-lib-builder-{source} -o output.o"}
                for source in ("gcc.c", "as.S", "cpp.cpp")
            ],
            indent=2,
        )
    )
    if zigbee_prebuilts:
        zb_dir = root / "managed_components" / "espressif__esp-zigbee-lib" / "lib" / target
        zb_dir.mkdir(parents=True, exist_ok=True)
        for archive in zigbee_prebuilts:
            (zb_dir / archive).write_bytes(b"fixture archive")
    for name in ("riscv", "main", "esp_trace", "espressif__esp-zigbee-lib", "after"):
        (build / f"lib{name}.a").write_bytes(b"fixture archive")
    (build / "build.ninja").write_text(
        "  LINK_FLAGS = -Wl,--gc-sections\n"
        f"  LINK_LIBRARIES = {link_libraries}\n"
        "  LINK_PATH = \n"
    )
    subprocess.run(
        ["bash", "tools/copy-libs.sh", target, variant, "qio", "n", "n", "", "", ""],
        cwd=root,
        env=dict(os.environ, IDF_PATH=str(root / "esp-idf"), HARVEST_ONLY="", MATTER_LIB_SUFFIX=""),
        check=True,
        capture_output=True,
        text=True,
    )
    return root / "out" / "tools" / "esp32-arduino-libs" / variant


class LinkArchiveExportTest(unittest.TestCase):
    def setUp(self):
        project = tempfile.TemporaryDirectory()
        self.addCleanup(project.cleanup)
        self.sdk = _export_fixture_sdk(
            Path(project.name),
            "libriscv.a "
            f"{WHOLE} libmain.a {NO_WHOLE} "
            f"{WHOLE} libesp_trace.a {NO_WHOLE} "
            f"{WHOLE} libespressif__esp-zigbee-lib.a {NO_WHOLE} "
            "libafter.a -lm",
            target="esp32c6",
            zigbee_prebuilts=(
                "libesp-zigbee-core.zczr.release.a",
                "libesp-zigbee-core.zed.release.a",
                "libesp-zigbee-idf.native.release.a",
                "libesp-zigbee-idf.remote.release.a",
                "libesp-zigbee.release.a",
            ),
        )

    def test_sdk_flags_keep_the_archive_inside_its_scope_and_gate_zigbee_adapter(self):
        flags = (self.sdk / "flags" / "ld_flags").read_text().split()
        self.assertIn("-Wl,--gc-sections", flags)
        self.assertNotIn(WHOLE, flags)
        self.assertNotIn(NO_WHOLE, flags)
        libraries = (self.sdk / "flags" / "ld_libs").read_text().split()
        self.assertEqual(libraries, ["-lriscv", WHOLE, TRACE, NO_WHOLE, "-lafter", "-lm"])
        self.assertFalse((self.sdk / "lib" / "libmain.a").exists())
        self.assertTrue((self.sdk / "lib" / "libespressif__esp-zigbee-lib.a").exists())

    @unittest.skipUnless(importlib.util.find_spec("SCons"), "optional SCons linker-argument test")
    def test_pioarduino_omits_zigbee_archives_when_zigbee_disabled(self):
        from SCons.Environment import Environment

        env = Environment(LIBS=["user"], CPPDEFINES=[])
        env.AddMethod(
            lambda _: SimpleNamespace(get_package_dir=lambda _: str(self.sdk.parent)),
            "PioPlatform",
        )
        env.AddMethod(
            lambda _: {"build.mcu": "esp32c6", "build.core": "esp32", "build.variant": "esp32c6", "name": "Fixture"},
            "BoardConfig",
        )
        script = self.sdk / "pioarduino-build.py"
        with patch("SCons.Script.DefaultEnvironment", return_value=env):
            exec(compile(script.read_text(), str(script), "exec"), {})
        self.assertEqual(
            [str(flag) for flag in env.subst_list("$_LIBFLAGS")[0]],
            ["-luser", "-lriscv", WHOLE, TRACE, NO_WHOLE, "-lafter", "-lm"],
        )

    @unittest.skipUnless(importlib.util.find_spec("SCons"), "optional SCons linker-argument test")
    def test_pioarduino_detects_native_vs_remote_zigbee_archives_without_soc_list(self):
        from SCons.Environment import Environment

        native_project = tempfile.TemporaryDirectory()
        self.addCleanup(native_project.cleanup)
        native_sdk = _export_fixture_sdk(
            Path(native_project.name),
            f"libriscv.a {WHOLE} libespressif__esp-zigbee-lib.a {NO_WHOLE} libafter.a -lm",
            target="esp32future_native",
            zigbee_prebuilts=(
                "libesp-zigbee-core.zczr.release.a",
                "libesp-zigbee-core.zed.release.a",
                "libesp-zigbee-idf.native.release.a",
                "libesp-zigbee-idf.remote.release.a",
                "libesp-zigbee.release.a",
            ),
        )

        remote_project = tempfile.TemporaryDirectory()
        self.addCleanup(remote_project.cleanup)
        remote_sdk = _export_fixture_sdk(
            Path(remote_project.name),
            f"libriscv.a {WHOLE} libespressif__esp-zigbee-lib.a {NO_WHOLE} libafter.a -lm",
            target="esp32future_remote",
            chip_variant="esp32future_remote_es",
            zigbee_prebuilts=(
                "libesp-zigbee-core.zczr.release.a",
                "libesp-zigbee-idf.remote.release.a",
                "libesp-zigbee.release.a",
            ),
        )

        no_zb_project = tempfile.TemporaryDirectory()
        self.addCleanup(no_zb_project.cleanup)
        no_zb_sdk = _export_fixture_sdk(
            Path(no_zb_project.name),
            "libriscv.a libafter.a -lm",
            target="esp32future_nozigbee",
        )

        for sdk, board_cfg, mode_define, expected_zigbee in (
            (
                native_sdk,
                {"build.mcu": "esp32future_native", "build.core": "esp32", "build.variant": "esp32future_native", "name": "Fixture"},
                "ZIGBEE_MODE_ZCZR",
                [WHOLE, ADAPTER, NO_WHOLE, "-lesp-zigbee-core.zczr.release", "-lesp-zigbee-idf.native.release", "-lesp-zigbee.release"],
            ),
            (
                native_sdk,
                {"build.mcu": "esp32future_native", "build.core": "esp32", "build.variant": "esp32future_native", "name": "Fixture"},
                "ZIGBEE_MODE_ED",
                [WHOLE, ADAPTER, NO_WHOLE, "-lesp-zigbee-core.zed.release", "-lesp-zigbee-idf.native.release", "-lesp-zigbee.release"],
            ),
            (
                remote_sdk,
                {
                    "build.mcu": "esp32future_remote",
                    "build.chip_variant": "esp32future_remote_es",
                    "build.core": "esp32",
                    "build.variant": "esp32future_remote",
                    "name": "Fixture",
                },
                "ZIGBEE_MODE_ZCZR",
                [WHOLE, ADAPTER, NO_WHOLE, "-lesp-zigbee-core.zczr.release", "-lesp-zigbee-idf.remote.release", "-lesp-zigbee.release"],
            ),
            (
                remote_sdk,
                {
                    "build.mcu": "esp32future_remote",
                    "build.chip_variant": "esp32future_remote_es",
                    "build.core": "esp32",
                    "build.variant": "esp32future_remote",
                    "name": "Fixture",
                },
                "ZIGBEE_MODE_ED",
                [],
            ),
            (
                no_zb_sdk,
                {"build.mcu": "esp32future_nozigbee", "build.core": "esp32", "build.variant": "esp32future_nozigbee", "name": "Fixture"},
                "ZIGBEE_MODE_ZCZR",
                [],
            ),
        ):
            with self.subTest(mcu=board_cfg["build.mcu"], mode=mode_define):
                env = Environment(LIBS=["user"], CPPDEFINES=[mode_define])
                env.AddMethod(
                    lambda _, s=sdk: SimpleNamespace(get_package_dir=lambda _: str(s.parent)),
                    "PioPlatform",
                )
                env.AddMethod(lambda _, cfg=board_cfg: cfg, "BoardConfig")
                script = sdk / "pioarduino-build.py"
                with patch("SCons.Script.DefaultEnvironment", return_value=env):
                    exec(compile(script.read_text(), str(script), "exec"), {})
                if callable(env["_LIBFLAGS"]):
                    env["_LIBFLAGS"].insert(0, "-Wl,--start-group")
                    env["_LIBFLAGS"].append("-Wl,--end-group")
                    expected = ["-Wl,--start-group", "-luser", *expected_zigbee, "-lriscv", "-lafter", "-lm", "-Wl,--end-group"]
                else:
                    expected = ["-luser", *expected_zigbee, "-lriscv", "-lafter", "-lm"]
                self.assertEqual([str(flag) for flag in env.subst_list("$_LIBFLAGS")[0]], expected)


if __name__ == "__main__":
    unittest.main()
