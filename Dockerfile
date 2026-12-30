# syntax=docker/dockerfile:1
### Dockerfile for SmartHomeNG with all plugins
#
# Stages:
#   base          python image + locale
#   source        SmartHomeNG core and plugins, without files not needed at runtime
#   requirements  generates requirements/all.txt for core and plugins
#   builder       builds and installs all requirements into /install
#   runtime       final image: base + runtime libraries + /install + source

### Versions - change them here and only here ####################################
# Debian release of the python image, fixed so apt package names don't change unnoticed
ARG PYTHON_VERSION="3.14"
ARG DEBIAN_RELEASE="trixie"
# tags (or branches) of github.com/smarthomeNG/smarthome and github.com/smarthomeNG/plugins,
# checked by tests/verify-versions.sh before the build
ARG SHNG_VER_CORE="v2.0.0"
ARG SHNG_VER_PLGN="v2.0.1"

### Plugin selection #############################################################
# PLGN_DEL: plugins removed completely, because they can't work inside a container
#   gpio, rcs1000n: need Raspberry Pi hardware
#   githubplugin:   installs plugins into the image, they are lost when the container is recreated
ARG PLGN_DEL="gpio githubplugin rcs1000n"
# PLGN_CONFLICT: plugins stay in the image, but their Python requirements are not installed
ARG PLGN_CONFLICT=""

### base #########################################################################
FROM python:${PYTHON_VERSION}-slim-${DEBIAN_RELEASE} AS base

ENV LANG=C.UTF-8
ENV LC_ALL=C.UTF-8

### source #######################################################################
FROM base AS source

ARG SHNG_VER_CORE SHNG_VER_PLGN PLGN_DEL

# ADD of a git repository needs no git in the image and leaves out the .git directory
ADD https://github.com/smarthomeNG/smarthome.git#${SHNG_VER_CORE} /usr/local/smarthome
ADD https://github.com/smarthomeNG/plugins.git#${SHNG_VER_PLGN} /usr/local/smarthome/plugins

WORKDIR /usr/local/smarthome
RUN set -eux; \
  # git and CI files (.github, .gitignore, ...) and other dot files
  find . -name ".git*" -prune -exec rm -rf {} +; \
  find . -name ".*" -type f -delete; \
  # development and documentation files
  rm -rf deprecated tests dev tools/* doc tox.ini setup.py; \
  find . -name "*.md" -type f -delete; \
  for i in $PLGN_DEL; do rm -rf "plugins/$i"; done

### requirements #################################################################
FROM source AS requirements

ARG PLGN_CONFLICT

# same call as SmartHomeNG does at startup (lib/shpypi.py), without starting SmartHomeNG
RUN set -eux; \
  for i in $PLGN_CONFLICT; do rm -rf "plugins/$i"; done; \
  python3 -c 'import os, bin.shngversion; from lib.shpypi import Shpypi; \
Shpypi(base=os.getcwd(), version=bin.shngversion.get_shng_version()).req_files.create_requirementsfile("all")'; \
  cat requirements/all.txt

### builder ######################################################################
FROM base AS builder

# headers and tools for requirements without prebuilt wheels
RUN set -eux; \
  apt-get update; \
  apt-get install -y --no-install-recommends \
    build-essential \
    libglib2.0-dev \
    librrd-dev \
    libudev-dev \
    libxml2-dev \
    libxslt1-dev \
    pkg-config \
    zlib1g-dev; \
  rm -rf /var/lib/apt/lists/*

COPY --from=requirements /usr/local/smarthome/requirements/all.txt /tmp/requirements.txt

# --prefix=/install: the runtime stage copies only the installed packages, not python itself
# setuptools: imported by miflora at runtime, python images >= 3.12 no longer ship it
# strip: remove debug symbols of packages built from source (prebuilt wheels contain none)
RUN set -eux; \
  python -m pip install --no-cache-dir --prefix=/install -r /tmp/requirements.txt setuptools; \
  find /install -type f -name "*.so*" -exec sh -c ' \
    for f; do \
      if readelf -S "$f" 2>/dev/null | grep -q "\.debug_info"; then echo "strip $f"; strip --strip-debug "$f"; fi; \
    done' sh {} +

### runtime ######################################################################
FROM base AS runtime

# runtime tools and libraries, before the application layers so they stay cached on updates
RUN set -eux; \
  # user smarthome:smarthome 1000:1000, entrypoint.sh can change the IDs (PUID, PGID)
  useradd --create-home --uid 1000 --user-group --shell /bin/bash smarthome; \
  apt-get update; \
  apt-get install -y --no-install-recommends \
    gosu \
    procps \
    unzip \
    # runtime libraries of compiled python packages (checked by tests/deps.sh)
    libmagic1t64 \
    librrd8t64 \
    libxml2 \
    libxslt1.1; \
  rm -rf /var/lib/apt/lists/*

COPY --from=builder /install /usr/local
COPY --from=source /usr/local/smarthome /usr/local/smarthome

# Volumes (see entrypoint.sh):
#   /mnt/conf  --config_dir     /mnt/data  --var_dir     /mnt/html  smartVISU
#   .not_mounted: hidden by a mounted volume - if visible, the entrypoint warns that data is not permanent
#   var -> /mnt/data: for plugins writing to <base>/var instead of using --var_dir (e.g. ical)
#   /var/www/html -> /mnt/html: default smartvisu_dir of the smartvisu plugin
#   requirements: SmartHomeNG writes requirement files there at startup
#   world writable: the container may also run as any user (docker run --user)
RUN set -eux; \
  mkdir -p /mnt/conf /mnt/data /mnt/html /var/www; \
  touch /mnt/conf/.not_mounted /mnt/data/.not_mounted; \
  chmod 0777 /mnt/conf /mnt/data /usr/local/smarthome/requirements; \
  ln -s /mnt/data /usr/local/smarthome/var; \
  ln -s /mnt/html /var/www/html

# expose ports for cli, websocket, admin interface
EXPOSE 2323 2424 8383

# and finalize
COPY --chmod=0755 entrypoint.sh shng_wrapper.sh /
ENTRYPOINT ["/entrypoint.sh"]
CMD ["--foreground"]
