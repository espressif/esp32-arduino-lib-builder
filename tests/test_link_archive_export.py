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


class LinkArchiveExportTest(unittest.TestCase):
    def setUp(self):
        project = tempfile.TemporaryDirectory()
        self.addCleanup(project.cleanup)
        root = Path(project.name)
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
        for name in ("riscv", "main", "espressif__esp-zigbee-lib", "after"):
            (build / f"lib{name}.a").write_bytes(b"fixture archive")
        (build / "build.ninja").write_text(
            "  LINK_FLAGS = -Wl,--gc-sections\n"
            "  LINK_LIBRARIES = libriscv.a "
            f"{WHOLE} libmain.a {NO_WHOLE} "
            f"{WHOLE} libespressif__esp-zigbee-lib.a {NO_WHOLE} "
            "libafter.a -lm\n"
            "  LINK_PATH = \n"
        )
        subprocess.run(
            ["bash", "tools/copy-libs.sh", "esp32c6", "esp32c6", "qio", "n", "n", "", "", ""],
            cwd=root,
            env=dict(os.environ, IDF_PATH=str(root / "esp-idf"), HARVEST_ONLY="", MATTER_LIB_SUFFIX=""),
            check=True,
            capture_output=True,
            text=True,
        )
        self.sdk = root / "out" / "tools" / "esp32-arduino-libs" / "esp32c6"

    def test_sdk_flags_keep_the_archive_inside_its_scope(self):
        flags = (self.sdk / "flags" / "ld_flags").read_text().split()
        self.assertIn("-Wl,--gc-sections", flags)
        self.assertNotIn(WHOLE, flags)
        self.assertNotIn(NO_WHOLE, flags)
        libraries = (self.sdk / "flags" / "ld_libs").read_text().split()
        self.assertEqual(libraries, ["-lriscv", WHOLE, NO_WHOLE, WHOLE, ADAPTER, NO_WHOLE, "-lafter", "-lm"])
        self.assertFalse((self.sdk / "lib" / "libmain.a").exists())

    @unittest.skipUnless(importlib.util.find_spec("SCons"), "optional SCons linker-argument test")
    def test_pioarduino_keeps_the_scope_in_the_expanded_link_arguments(self):
        from SCons.Environment import Environment

        env = Environment(LIBS=["user"], CPPDEFINES=["ZIGBEE_MODE_ZCZR"])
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
            [
                "-luser",
                "-lesp-zigbee-core.zczr.release",
                "-lesp-zigbee.release",
                "-lesp-zigbee-idf.native.release",
                "-lriscv",
                WHOLE,
                NO_WHOLE,
                WHOLE,
                ADAPTER,
                NO_WHOLE,
                "-lafter",
                "-lm",
            ],
        )


if __name__ == "__main__":
    unittest.main()
