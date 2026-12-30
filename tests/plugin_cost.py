"""plugin_cost.py - runs inside the image, called by tests/report.sh

Prints as markdown how many MB of Python packages each plugin pulls into the image:
  exclusive  - packages only this plugin needs: saved when the plugin is removed from the full image
  standalone - packages this plugin needs beyond the core: added to an image with core + this plugin only
"""

import importlib.metadata
import re
import sys
from pathlib import Path

try:
    from packaging.requirements import InvalidRequirement, Requirement
except ImportError:
    from pip._vendor.packaging.requirements import InvalidRequirement, Requirement

SHNG = Path(sys.argv[1] if len(sys.argv) > 1 else '/usr/local/smarthome')
TOP = 25


def normalize(name):
    return re.sub(r'[-_.]+', '-', name).lower()


def mb(size):
    return f'{size / 1e6:.1f}'


def dist_size(dist):
    size = 0
    for file in dist.files or []:
        path = Path(dist.locate_file(file))
        if path.is_file():
            size += path.stat().st_size
    return size


DISTS = {normalize(dist.metadata['Name']): dist for dist in importlib.metadata.distributions()}
SIZES = {name: dist_size(dist) for name, dist in DISTS.items()}


def applies(requirement, extras=('',)):
    return requirement.marker is None or any(requirement.marker.evaluate({'extra': e}) for e in extras)


def parse(line):
    try:
        return Requirement(line)
    except InvalidRequirement:
        return None


def closure(requirements):
    """installed distributions needed by the requirements, including their dependencies"""
    found = set()
    seen = set()  # (distribution, extras), each combination is resolved once
    todo = list(requirements)
    while todo:
        requirement = todo.pop()
        name = normalize(requirement.name)
        key = (name, frozenset(requirement.extras))
        if name not in DISTS or key in seen:
            continue
        seen.add(key)
        found.add(name)
        for dependency in filter(None, map(parse, DISTS[name].requires or [])):
            if applies(dependency, ('', *requirement.extras)):
                todo.append(dependency)
    return found


def read_requirements(path):
    requirements = []
    for line in path.read_text(errors='replace').splitlines():
        line = line.split('#')[0].strip()
        if not line or line.startswith('-'):
            continue
        requirement = parse(line)
        if requirement and applies(requirement):
            requirements.append(requirement)
    return requirements


def main():
    core_files = [path for path in SHNG.rglob('requirements.txt')
                  if 'plugins' not in path.relative_to(SHNG).parts]
    core = closure(req for path in core_files for req in read_requirements(path))

    plugins = {}
    for path in sorted(SHNG.glob('plugins/*/requirements.txt')):
        plugins[path.parent.name] = closure(read_requirements(path)) - core

    users = {}  # distribution -> plugins needing it
    for plugin, dists in plugins.items():
        for name in dists:
            users.setdefault(name, set()).add(plugin)

    total = sum(SIZES.values())
    core_size = sum(SIZES[name] for name in core)
    used = core | set(users)
    print(f'Python packages: **{mb(total)} MB** in {len(DISTS)} distributions. '
          f'Core: {mb(core_size)} MB, plugins: {mb(sum(SIZES[name] for name in users))} MB, '
          f'needed by nobody: {mb(sum(SIZES[name] for name in DISTS.keys() - used))} MB '
          f'({", ".join(sorted(DISTS.keys() - used)) or "-"})')
    print()

    rows = []
    for plugin, dists in plugins.items():
        exclusive = sum(SIZES[name] for name in dists if users[name] == {plugin})
        standalone = sum(SIZES[name] for name in dists)
        plugin_dir = sum(path.stat().st_size for path in (SHNG / 'plugins' / plugin).rglob('*') if path.is_file())
        rows.append((exclusive, standalone, plugin_dir, plugin))
    print(f'#### Plugins with most exclusive packages (top {TOP})')
    print()
    print('| Plugin | exclusive MB | standalone MB | plugin files MB |')
    print('|---|--:|--:|--:|')
    for exclusive, standalone, plugin_dir, plugin in sorted(rows, reverse=True)[:TOP]:
        print(f'| {plugin} | {mb(exclusive)} | {mb(standalone)} | {mb(plugin_dir)} |')
    print()

    print(f'#### Biggest packages and who needs them (top {TOP})')
    print()
    print('| Package | MB | needed by |')
    print('|---|--:|---|')
    for name in sorted(DISTS, key=SIZES.get, reverse=True)[:TOP]:
        needed_by = ['**core**'] if name in core else sorted(users.get(name, [])) or ['-']
        print(f'| {name} | {mb(SIZES[name])} | {", ".join(needed_by)} |')


main()
