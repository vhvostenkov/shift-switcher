"""Keep the macOS identity used by the stable 1.2.6 release across updates."""
import os
import plistlib
import subprocess
from pathlib import Path


BUNDLE = 'local.viktor.ShiftSwitcher'
PUBLISHER = '3f11e6476b7cae56b8d8dc609ef24a694823b9af'


def verify_mac(app: Path, version: str):
    with (app / 'Contents/Info.plist').open('rb') as stream:
        info = plistlib.load(stream)
    if (info.get('CFBundleIdentifier') != BUNDLE or
            info.get('CFBundleShortVersionString') != version or
            info.get('CFBundleExecutable') != 'Shift Switcher'):
        raise ValueError('Unexpected stable app identity or version')
    helper = app / 'Contents/Helpers/ShiftRecovery'
    if not helper.is_file() or helper.is_symlink() or not os.access(helper, os.X_OK):
        raise ValueError('Missing executable ShiftRecovery')
    expected = f'identifier "{BUNDLE}" and certificate leaf = H"{PUBLISHER}"'
    for path, identifier in ((app, BUNDLE), (helper, BUNDLE + '.Recovery')):
        requirement = f'identifier "{identifier}" and certificate leaf = H"{PUBLISHER}"'
        subprocess.run(['/usr/bin/codesign', '--verify', '--strict', '--deep',
                        '-R=' + requirement, path], check=True)
    # A valid signature alone does not ensure the app still declares the same
    # designated requirement. Changing it can invalidate existing permissions.
    result = subprocess.run(['/usr/bin/codesign', '-d', '-r-', app], check=True,
                            capture_output=True, text=True)
    if 'designated => ' + expected not in (result.stdout + result.stderr).splitlines():
        raise ValueError('Stable Mac designated requirement changed')
