#!/usr/bin/env python3
"""Exercise signed bundle replacements in temporary directories with headless apps."""

import json
import os
import pathlib
import plistlib
import shutil
import subprocess
import tempfile
import unittest

IDENTIFIER = 'com.example.update-fixture'
TOOLS = pathlib.Path(__file__).resolve().parent
FIXTURE = r"""
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int main(int argc, char **argv) {
    FILE *log = fopen(getenv("UPDATE_FIXTURE_LOG"), "a");
    if (!log) return 2;
    fprintf(log, "%s", FIXTURE_VERSION);
    for (int i = 1; i < argc; ++i) fprintf(log, " %s", argv[i]);
    fputc('\n', log);
    fclose(log);
    const char *ready = getenv("KD_UPDATE_READY_FILE");
    if (!ready) return 0;
    if (FIXTURE_FAIL) return 3;
    FILE *marker = fopen(ready, "w");
    if (!marker) return 4;
    fprintf(marker, "%d", getpid());
    fclose(marker);
    sleep(3);
    return 0;
}
"""


def run(*args, **kwargs):
    return subprocess.run(args, capture_output=True, text=True, check=True, **kwargs)


class UpdateInstallerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temporary = tempfile.TemporaryDirectory(prefix='app-update-test-')
        cls.addClassCleanup(cls.temporary.cleanup)
        cls.root = pathlib.Path(cls.temporary.name)
        cls.identities = [cls.identity(label) for label in ('fixture', 'other-fixture')]
        cls.helper = cls.root / 'update-bundle'
        run('xcrun', 'clang', '-Wall', '-Wextra', '-Werror',
            '-framework', 'CoreFoundation', '-framework', 'Security',
            TOOLS / 'update-bundle.c', '-o', cls.helper)
        cls.source = cls.root / 'fixture.c'
        cls.source.write_text(FIXTURE)
        cls.good = cls.archive('valid')
        cls.tampered = cls.archive('tampered', corrupt=True)
        cls.other = cls.archive('wrong-identity', identity=1)
        cls.bad_launch = cls.archive('bad-launch', fail_launch=True)

    @classmethod
    def identity(cls, label):
        cert, key = cls.root / (label + '.crt'), cls.root / (label + '.key')
        run('openssl', 'req', '-x509', '-nodes', '-newkey', 'rsa:2048',
            '-days', '1', '-subj', f'/CN={label}',
            '-addext', 'basicConstraints=critical,CA:FALSE',
            '-addext', 'keyUsage=critical,digitalSignature',
            '-addext', 'extendedKeyUsage=codeSigning',
            '-keyout', key, '-out', cert)
        fingerprint = run('openssl', 'x509', '-in', cert, '-noout', '-fingerprint', '-sha1')
        fingerprint = fingerprint.stdout.strip().split('=')[1].replace(':', '')
        return cert, key, fingerprint

    @classmethod
    def bundle(cls, path, version, *, identity=0, fail_launch=False):
        contents = path / 'Contents'
        (contents / 'MacOS').mkdir(parents=True)
        (contents / 'Resources').mkdir()
        (contents / 'Helpers').mkdir()
        agent = contents / 'Library/LoginItems/UpdateFixture Agent.app/Contents'
        (agent / 'MacOS').mkdir(parents=True)
        (agent / 'Info.plist').write_bytes(plistlib.dumps({
            'CFBundleIdentifier': IDENTIFIER + '.agent', 'CFBundleExecutable': 'Agent',
            'CFBundleName': 'UpdateFixture Agent', 'CFBundlePackageType': 'APPL',
            'CFBundleShortVersionString': version, 'CFBundleVersion': version,
        }))
        shutil.copy2(cls.helper, contents / 'Helpers/update-bundle')
        executable = contents / 'MacOS/UpdateFixture'
        run('xcrun', 'clang', f'-DFIXTURE_VERSION="{version}"',
            f'-DFIXTURE_FAIL={int(fail_launch)}', cls.source, '-o', executable)
        shutil.copy2(executable, agent / 'MacOS/Agent')
        (contents / 'Info.plist').write_bytes(plistlib.dumps({
            'CFBundleIdentifier': IDENTIFIER, 'CFBundleExecutable': 'UpdateFixture',
            'CFBundleName': 'UpdateFixture', 'CFBundlePackageType': 'APPL',
            'CFBundleShortVersionString': version, 'CFBundleVersion': version,
        }))
        (contents / 'Resources/version.txt').write_text(version)
        cert, key, fingerprint = cls.identities[identity]
        requirement = cls.root / 'requirements'
        run('csreq', '-r', f'=identifier "{IDENTIFIER}" and certificate leaf = H"{fingerprint}"',
            '-b', requirement)
        try:
            run('rcodesign', 'sign', '--pem-source', cert, '--pem-source', key,
                '--timestamp-url', 'none', '--binary-identifier', IDENTIFIER,
                '--code-requirements-file', requirement, path)
        except subprocess.CalledProcessError as error:
            raise RuntimeError(error.stderr or error.stdout) from error

    @classmethod
    def archive(cls, name, *, corrupt=False, identity=0, fail_launch=False):
        app = cls.root / name / 'UpdateFixture.app'
        cls.bundle(app, '0.2.0', identity=identity, fail_launch=fail_launch)
        run('codesign', '--verify', '--deep', '--strict', app)
        if corrupt:
            (app / 'Contents/Resources/version.txt').write_text('changed after signing')
        archive = cls.root / (name + '.zip')
        run('ditto', '-c', '-k', '--keepParent', app, archive)
        return archive

    def prepare(self, name, *, archive=None, version='0.2.0'):
        directory = self.root / name
        directory.mkdir()
        target = directory / 'Installed.app'
        self.bundle(target, '0.1.0')
        download = directory / 'updates/staged'
        download.mkdir(parents=True)
        script = download / 'apply.sh'
        shutil.copy2(TOOLS / 'apply-update.sh', script)
        artifact = download / 'update.zip'
        shutil.copy2(archive or self.good, artifact)
        result = subprocess.run(['sh', script, 'prepare', artifact, target, IDENTIFIER, version],
                                capture_output=True, text=True, timeout=30)
        return target, script, artifact, result

    def apply(self, name, *, archive=None, mode='window'):
        target, script, artifact, prepared = self.prepare(name, archive=archive)
        self.assertEqual(prepared.returncode, 0, prepared.stderr)
        work = pathlib.Path(prepared.stdout.strip())
        self.assertEqual(work.parent, target.parent)
        self.assertEqual(self.version(target), '0.1.0')
        log = target.parent / 'restarts.log'
        finished = subprocess.Popen(['true'])
        finished.wait()
        result = subprocess.run(
            ['sh', script, 'apply', artifact, target, work, str(finished.pid), mode,
             target.parent, '0.2.0'],
            env=dict(os.environ, UPDATE_FIXTURE_LOG=str(log)),
            capture_output=True, text=True, timeout=30)
        self.assertFalse(artifact.exists())
        self.assertFalse(script.exists())
        outcome = json.loads((target.parent / 'updates/install-outcome.json').read_bytes())
        return target, result, outcome, log.read_text().splitlines() if log.exists() else []

    @staticmethod
    def version(bundle):
        return plistlib.loads((bundle / 'Contents/Info.plist').read_bytes())['CFBundleShortVersionString']

    def test_zip_replaces_app_and_agent_and_reopens_window(self):
        app, result, outcome, restarts = self.apply('success')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(outcome['succeeded'])
        self.assertEqual(self.version(app), '0.2.0')
        self.assertEqual(self.version(app / 'Contents/Library/LoginItems/UpdateFixture Agent.app'), '0.2.0')
        self.assertEqual(restarts, ['0.2.0'])

    def test_zip_relaunch_preserves_tray_state(self):
        _, result, _, restarts = self.apply('tray', mode='tray')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(restarts, ['0.2.0 --update-start-in-tray'])

    def test_exit_installs_without_relaunch(self):
        app, result, outcome, restarts = self.apply('quit', mode='quit')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(outcome['succeeded'])
        self.assertEqual(self.version(app), '0.2.0')
        self.assertEqual(restarts, [])

    def test_different_signing_identity_is_rejected_before_exit(self):
        app, _, _, result = self.prepare('different-signer', archive=self.other)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('signing requirement', result.stderr)
        self.assertEqual(self.version(app), '0.1.0')
        self.assertEqual(list(app.parent.glob('.app-update.*')), [])

    def test_modified_signature_leaves_original(self):
        app, _, _, result = self.prepare('signature-mismatch', archive=self.tampered)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('signing requirement', result.stderr)
        self.assertEqual(self.version(app), '0.1.0')

    def test_version_mismatch_leaves_original(self):
        app, _, _, result = self.prepare('version-mismatch', version='0.3.0')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('version does not match', result.stderr)
        self.assertEqual(self.version(app), '0.1.0')

    def test_failed_launch_rolls_back_and_reopens_old_app_in_tray(self):
        app, result, outcome, restarts = self.apply('launch-failure', archive=self.bad_launch, mode='tray')
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(outcome['succeeded'])
        self.assertIn('restored', outcome['error'])
        self.assertEqual(self.version(app), '0.1.0')
        self.assertEqual(restarts, ['0.2.0 --update-start-in-tray', '0.1.0 --update-start-in-tray'])


if __name__ == '__main__':
    unittest.main(verbosity=2)
