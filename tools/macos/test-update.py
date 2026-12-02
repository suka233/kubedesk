#!/usr/bin/env python3
"""Exercise real DMG replacement/rollback without launching a user interface."""
import os
import pathlib
import plistlib
import shutil
import subprocess
import tempfile
import unittest


class UpdateInstallerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory(prefix='app-update-test-')
        cls.root = pathlib.Path(cls.temporary.name)
        cls.good = cls.image('valid', False)
        cls.bad = cls.image('invalid', True)
        cls.bin = cls.root / 'bin'
        cls.bin.mkdir()
        opener = cls.bin / 'open'
        opener.write_text('#!/bin/sh\nprintf "%s\\n" "$1" >> "$UPDATE_TEST_OPEN_LOG"\nexit "${UPDATE_TEST_OPEN_FAIL:-0}"\n')
        opener.chmod(0o755)

    @classmethod
    def tearDownClass(cls):
        cls.temporary.cleanup()

    @staticmethod
    def bundle(path, version):
        contents = path / 'Contents'
        (contents / 'MacOS').mkdir(parents=True)
        (contents / 'Resources').mkdir()
        executable = contents / 'MacOS/UpdateFixture'
        shutil.copyfile(shutil.which('true'), executable)
        executable.chmod(0o755)
        (contents / 'Info.plist').write_bytes(plistlib.dumps({
            'CFBundleIdentifier': 'com.example.update-fixture', 'CFBundleExecutable': 'UpdateFixture',
            'CFBundleName': 'UpdateFixture', 'CFBundlePackageType': 'APPL',
            'CFBundleShortVersionString': version, 'CFBundleVersion': version,
        }))
        (contents / 'Resources/version.txt').write_text(version)
        subprocess.run(['codesign', '--force', '--sign', '-', str(path)], check=True, capture_output=True)

    @classmethod
    def image(cls, name, corrupt):
        staging = cls.root / name
        app = staging / 'UpdateFixture.app'
        cls.bundle(app, '0.2.0')
        if corrupt:
            (app / 'Contents/Resources/version.txt').write_text('changed after signing')
        image = cls.root / (name + '.dmg')
        subprocess.run(['hdiutil', 'create', '-ov', '-format', 'UDZO', '-srcfolder', str(staging), str(image)], check=True, capture_output=True)
        return image

    def run_installer(self, name, *, version='0.2.0', corrupt=False, fail_open=False):
        directory = self.root / name
        directory.mkdir()
        target = directory / 'Installed.app'
        self.bundle(target, '0.1.0')
        script = directory / 'apply.sh'
        shutil.copy2(pathlib.Path(__file__).with_name('apply-update.sh'), script)
        artifact = directory / 'update.dmg'
        shutil.copy2(self.bad if corrupt else self.good, artifact)
        marker = directory / 'restart.log'
        finished = subprocess.Popen(['true'])
        finished.wait()
        result = subprocess.run(['sh', str(script), str(artifact), str(target), str(finished.pid), 'com.example.update-fixture', version],
            env=dict(os.environ, PATH=str(self.bin) + os.pathsep + os.environ['PATH'], UPDATE_TEST_OPEN_LOG=str(marker), UPDATE_TEST_OPEN_FAIL='1' if fail_open else '0'), capture_output=True, text=True, timeout=60)
        actual = plistlib.loads((target / 'Contents/Info.plist').read_bytes())['CFBundleShortVersionString']
        self.assertFalse(artifact.exists())
        self.assertFalse(script.exists())
        self.assertIn(str(target), marker.read_text())
        return result, actual, directory

    def test_installs_verified_bundle_and_retains_previous(self):
        result, version, directory = self.run_installer('success')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(version, '0.2.0')
        self.assertEqual(len(list(directory.glob('.app-update.*/previous.app'))), 1)

    def test_version_mismatch_leaves_original_and_requests_restart(self):
        result, version, _ = self.run_installer('version-mismatch', version='0.3.0')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(version, '0.1.0')

    def test_modified_signature_leaves_original(self):
        result, version, _ = self.run_installer('signature-mismatch', corrupt=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(version, '0.1.0')

    def test_failed_restart_rolls_back_the_replacement(self):
        result, version, directory = self.run_installer('restart-failure', fail_open=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(version, '0.1.0')
        self.assertEqual(len(list(directory.glob('.app-update.*/rejected.app'))), 1)


if __name__ == '__main__':
    unittest.main(verbosity=2)
