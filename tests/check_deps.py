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

try:
    from packaging.requirements import InvalidRequirement, Requirement
except ImportError:
    from pip._vendor.packaging.requirements import InvalidRequirement, Requirement

SHNG = Path('/usr/local/smarthome')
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


def check_requirements():
    """every requirement of core and plugins is installed in a matching version"""
    section('requirements of core and plugins')
    files = sorted([*SHNG.glob('lib/requirements.txt'), *SHNG.glob('modules/*/requirements.txt'),
                    *SHNG.glob('plugins/*/requirements.txt')])
    installed = {normalize(dist.metadata['Name']): dist.version for dist in importlib.metadata.distributions()}
    problems = 0
    for file in files:
        for line in file.read_text(errors='replace').splitlines():
            line = line.split('#')[0].strip()
            if not line or line.startswith('-'):
                continue
            try:
                requirement = Requirement(line)
            except InvalidRequirement:
                print(f'INVALID {file.relative_to(SHNG)}: {line}')
                problems += 1
                continue
            if requirement.marker and not requirement.marker.evaluate({'extra': ''}):
                continue
            version = installed.get(normalize(requirement.name))
            if version is None:
                print(f'MISSING  {file.relative_to(SHNG)}: {line}')
                problems += 1
            elif not requirement.specifier.contains(version, prereleases=True):
                print(f'VERSION  {file.relative_to(SHNG)}: {line} (installed {version})')
                problems += 1
    print(f'{len(files)} requirement files checked, {problems} problems')
    return problems == 0


def is_elf(path):
    """shared object or executable binary, e.g. bluepy-helper"""
    if not path.is_file() or not (re.search(r'\.so(\.\d+)*$', path.name) or os.access(path, os.X_OK)):
        return False
    with path.open('rb') as file:
        return file.read(4) == b'\x7fELF'


def check_shared_libraries():
    section('shared libraries (ldd)')
    site_dirs = {Path(sysconfig.get_paths()[key]) for key in ('purelib', 'platlib')}
    missing = {}  # library -> [binaries needing it]
    for site_dir in sorted(site_dirs):
        for path in filter(is_elf, site_dir.rglob('*')):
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
    """importable top-level modules of a distribution

    Derived from the installed files (RECORD), because top_level.txt is often outdated
    (e.g. pycares lists '_cares', which is installed as 'pycares._cares').
    Namespace packages yield their first regular package, e.g. 'google.protobuf'.
    """
    if dist.files is None:
        top_level = dist.read_text('top_level.txt') or ''
        return {name for name in top_level.split() if name.isidentifier() and name not in NO_MODULE}

    files = {file.as_posix() for file in dist.files}
    names = set()
    for file in dist.files:
        parts = file.parts
        if file.suffix not in ('.py', '.so') or parts[0] in NO_MODULE:
            continue
        if len(parts) == 1:
            names.add(file.name.split('.')[0])  # six.py, _foo.cpython-314-x86_64-linux-gnu.so
            continue
        for depth in range(1, len(parts)):
            if '/'.join(parts[:depth]) + '/__init__.py' in files:
                names.add('.'.join(parts[:depth]))
                break
    return {name for name in names if all(part.isidentifier() for part in name.split('.'))}


def try_import(module):
    try:
        result = subprocess.run([sys.executable, '-c', f'import {module}'],
                                capture_output=True, text=True, timeout=IMPORT_TIMEOUT)
    except subprocess.TimeoutExpired:
        return f'timeout after {IMPORT_TIMEOUT}s'
    if result.returncode == 0:
        return None
    return exception_line(result.stderr) or f'exit code {result.returncode}'


def exception_line(stderr):
    """first line of the exception message, which may span several lines (e.g. GitPython)"""
    lines = stderr.strip().splitlines()
    frames = [i for i, line in enumerate(lines) if line.startswith('  File ')]
    for line in lines[frames[-1] + 1 if frames else 0:]:
        if not line.startswith(' '):
            return line
    return lines[-1] if lines else ''


def normalize(name):
    return re.sub(r'[-_.]+', '-', name).lower()


def required_by():
    """distribution name -> names of the distributions requiring it"""
    reverse = {}
    for dist in importlib.metadata.distributions():
        for requirement in dist.requires or []:
            if 'extra ==' in requirement:
                continue
            name = re.match(r'[A-Za-z0-9._-]+', requirement).group()
            reverse.setdefault(normalize(name), set()).add(dist.metadata['Name'])
    return reverse


def check_imports():
    section('import all installed packages')
    modules = {}  # module -> distribution
    for dist in importlib.metadata.distributions():
        for module in top_level_modules(dist):
            modules.setdefault(module, dist)
    skipped = sorted(SKIP & modules.keys())
    to_import = sorted(modules.keys() - SKIP)

    with concurrent.futures.ThreadPoolExecutor(max_workers=2 * (os.cpu_count() or 1)) as pool:
        errors = dict(zip(to_import, pool.map(try_import, to_import)))
    failed = {module: error for module, error in errors.items() if error}

    reverse = required_by()
    for module, error in failed.items():
        dist = modules[module]
        users = ', '.join(sorted(reverse.get(normalize(dist.metadata['Name']), []))) or '-'
        print(f"FAILED {module} ({dist.metadata['Name']} {dist.version}, required by: {users}): {error}")
    if skipped:
        print(f'skipped (tests/import-skip.txt): {", ".join(skipped)}')
    print(f'{len(to_import) - len(failed)} of {len(to_import)} modules imported')
    return not failed


def main():
    print(f'Python {sys.version}')
    results = {
        'pip check': check_pip(),
        'requirements': check_requirements(),
        'shared libraries': check_shared_libraries(),
        'imports': check_imports(),
    }
    section('result')
    for name, ok in results.items():
        print(f'{"OK    " if ok else "FAILED"} {name}')
    sys.exit(0 if all(results.values()) else 1)


main()
