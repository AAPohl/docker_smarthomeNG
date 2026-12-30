"""check_deps.py - runs inside the image, called by tests/deps.sh

Arguments: top-level module names which are not imported.
"""

import concurrent.futures
import importlib.metadata
import os
import re
import subprocess
import sys
import sysconfig
from pathlib import Path

SKIP = set(sys.argv[1:])
# top-level names some packages ship, but which are no importable part of the package
NO_MODULE = {'test', 'tests', 'testing', 'doc', 'docs', 'example', 'examples', 'benchmarks', 'scripts', 'bin'}
IMPORT_TIMEOUT = 60


def section(title):
    print(f'\n=== {title} ===', flush=True)


def check_pip():
    section('pip check')
    result = subprocess.run([sys.executable, '-m', 'pip', 'check'], capture_output=True, text=True)
    print((result.stdout + result.stderr).strip())
    return result.returncode == 0


def check_shared_libraries():
    section('shared libraries (ldd)')
    site_dirs = {Path(sysconfig.get_paths()[key]) for key in ('purelib', 'platlib')}
    missing = {}  # library -> [extension modules needing it]
    for site_dir in sorted(site_dirs):
        for path in site_dir.rglob('*'):
            if not re.search(r'\.so(\.\d+)*$', path.name) or not path.is_file():
                continue
            ldd = subprocess.run(['ldd', str(path)], capture_output=True, text=True)
            for line in ldd.stdout.splitlines():
                if 'not found' in line:
                    missing.setdefault(line.split('=>')[0].strip(), []).append(path)
    for library, users in sorted(missing.items()):
        print(f'MISSING {library}, needed by:')
        for path in users:
            print(f'    {path}')
    if not missing:
        print('all shared libraries found')
    return not missing


def top_level_modules(dist):
    """importable top-level modules of a distribution"""
    top_level = dist.read_text('top_level.txt')
    if top_level:
        names = set(top_level.split())
    else:
        names = set()
        for file in dist.files or []:
            if len(file.parts) == 1 and file.suffix in ('.py', '.so'):
                names.add(file.name.split('.')[0])  # six.py, _foo.cpython-314-x86_64-linux-gnu.so
            elif len(file.parts) == 2 and file.parts[1] == '__init__.py':
                names.add(file.parts[0])
    return {name for name in names if name.isidentifier() and name not in NO_MODULE}


def try_import(module):
    try:
        result = subprocess.run([sys.executable, '-c', f'import {module}'],
                                capture_output=True, text=True, timeout=IMPORT_TIMEOUT)
    except subprocess.TimeoutExpired:
        return f'timeout after {IMPORT_TIMEOUT}s'
    if result.returncode == 0:
        return None
    stderr = result.stderr.strip()
    return stderr.splitlines()[-1] if stderr else f'exit code {result.returncode}'


def check_imports():
    section('import all installed packages')
    modules = {}  # module -> distribution
    for dist in importlib.metadata.distributions():
        for module in top_level_modules(dist):
            modules.setdefault(module, f"{dist.metadata['Name']} {dist.version}")
    skipped = sorted(SKIP & modules.keys())
    to_import = sorted(modules.keys() - SKIP)

    with concurrent.futures.ThreadPoolExecutor(max_workers=2 * (os.cpu_count() or 1)) as pool:
        errors = dict(zip(to_import, pool.map(try_import, to_import)))
    failed = {module: error for module, error in errors.items() if error}

    for module, error in failed.items():
        print(f'FAILED {module} ({modules[module]}): {error}')
    if skipped:
        print(f'skipped (tests/import-skip.txt): {", ".join(skipped)}')
    print(f'{len(to_import) - len(failed)} of {len(to_import)} modules imported')
    return not failed


def main():
    print(f'Python {sys.version}')
    results = {
        'pip check': check_pip(),
        'shared libraries': check_shared_libraries(),
        'imports': check_imports(),
    }
    section('result')
    for name, ok in results.items():
        print(f'{"OK    " if ok else "FAILED"} {name}')
    sys.exit(0 if all(results.values()) else 1)


main()
