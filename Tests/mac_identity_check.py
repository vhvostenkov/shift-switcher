"""Check the real Mac release and rejection paths on a temporary copy only."""
import argparse
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
from mac_identity import verify_mac


parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('archive', type=Path)
parser.add_argument('version')
args = parser.parse_args()
with tempfile.TemporaryDirectory() as folder:
    subprocess.run(['/usr/bin/ditto', '-x', '-k', args.archive, folder], check=True)
    app = Path(folder) / 'Shift Switcher.app'
    helper = app / 'Contents/Helpers/ShiftRecovery'

    def reject(scenario, version=args.version):
        try:
            verify_mac(app, version)
        except (ValueError, subprocess.CalledProcessError):
            print('Rejected:', scenario)
            return
        raise AssertionError(scenario)

    verify_mac(app, args.version)
    reject('wrong version', args.version + '.0')
    mode = helper.stat().st_mode
    helper.chmod(0o644)
    reject('non-executable helper')
    helper.chmod(mode)
    saved = helper.rename(Path(folder) / 'helper')
    reject('missing helper')
    saved.rename(helper)
    verify_mac(app, args.version)
    subprocess.run(['/usr/bin/codesign', '--force', '-s', '-', app], check=True)
    reject('ad-hoc replacement')
    print('Mac release identity checks passed')
