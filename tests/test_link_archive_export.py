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


def _export_fixture_sdk(root: Path, link_libraries: str, target: str = "esp32c6") -> Path:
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
    for name in ("riscv", "main", "esp_trace", "espressif__esp-zigbee-lib", "after"):
        (build / f"lib{name}.a").write_bytes(b"fixture archive")
    (build / "build.ninja").write_text(
        "  LINK_FLAGS = -Wl,--gc-sections\n"
        f"  LINK_LIBRARIES = {link_libraries}\n"
        "  LINK_PATH = \n"
    )
    subprocess.run(
        ["bash", "tools/copy-libs.sh", target, target, "qio", "n", "n", "", "", ""],
        cwd=root,
        env=dict(os.environ, IDF_PATH=str(root / "esp-idf"), HARVEST_ONLY="", MATTER_LIB_SUFFIX=""),
        check=True,
        capture_output=True,
        text=True,
    )
    return root / "out" / "tools" / "esp32-arduino-libs" / target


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
            lambda _: {"build.mcu": "esp32s3", "build.core": "esp32", "build.variant": "esp32s3", "name": "Fixture"},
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
    def test_pioarduino_keeps_the_scope_in_the_expanded_link_arguments(self):
        from SCons.Environment import Environment

        project = tempfile.TemporaryDirectory()
        self.addCleanup(project.cleanup)
        sdk_without_global_wa = _export_fixture_sdk(
            Path(project.name),
            f"libriscv.a {WHOLE} libespressif__esp-zigbee-lib.a {NO_WHOLE} libafter.a -lm",
            target="esp32s3",
        )
        for mcu, mode_define, core_lib, radio_lib in (
            ("esp32c6", "ZIGBEE_MODE_ZCZR", "-lesp-zigbee-core.zczr.release", "-lesp-zigbee-idf.native.release"),
            ("esp32h4", "ZIGBEE_MODE_ED", "-lesp-zigbee-core.zed.release", "-lesp-zigbee-idf.native.release"),
            ("esp32s3", "ZIGBEE_MODE_ZCZR", "-lesp-zigbee-core.zczr.release", "-lesp-zigbee-idf.remote.release"),
            ("esp32s3", "ZIGBEE_MODE_ED", "-lesp-zigbee-core.zed.release", "-lesp-zigbee-idf.remote.release"),
        ):
            with self.subTest(mcu=mcu, mode=mode_define):
                env = Environment(LIBS=["user"], CPPDEFINES=[mode_define])
                env.AddMethod(
                    lambda _: SimpleNamespace(get_package_dir=lambda _: str(sdk_without_global_wa.parent)),
                    "PioPlatform",
                )
                env.AddMethod(
                    lambda _, m=mcu: {"build.mcu": m, "build.core": "esp32", "build.variant": m, "name": "Fixture"},
                    "BoardConfig",
                )
                script = sdk_without_global_wa / "pioarduino-build.py"
                with patch("SCons.Script.DefaultEnvironment", return_value=env):
                    exec(compile(script.read_text(), str(script), "exec"), {})
                env["_LIBFLAGS"].insert(0, "-Wl,--start-group")
                env["_LIBFLAGS"].append("-Wl,--end-group")
                self.assertEqual(
                    [str(flag) for flag in env.subst_list("$_LIBFLAGS")[0]],
                    [
                        "-Wl,--start-group",
                        "-luser",
                        WHOLE,
                        ADAPTER,
                        NO_WHOLE,
                        core_lib,
                        radio_lib,
                        "-lesp-zigbee.release",
                        "-lriscv",
                        "-lafter",
                        "-lm",
                        "-Wl,--end-group",
                    ],
                )


if __name__ == "__main__":
    unittest.main()
