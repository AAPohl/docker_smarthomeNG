# syntax=docker/dockerfile:1
### Dockerfile for SmartHomeNG with all plugins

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

### select python base image ####################################################
FROM python:${PYTHON_VERSION}-slim-${DEBIAN_RELEASE} AS python-base

ENV LANG=C.UTF-8
ENV LC_ALL=C.UTF-8

### Build Stage 1 - clone smarthome NG from Git #################################
FROM python-base AS stage1

# install git
RUN set -eux; apt-get update; apt-get install -y --no-install-recommends \
    ca-certificates git; \
  rm -rf /var/lib/apt/lists/*

ARG SHNG_VER_CORE SHNG_VER_PLGN PLGN_DEL

# clone smarthomeNG from Git
WORKDIR /usr/local/smarthome
RUN set -eux; \
# clone SmarthomeNG
  git -c advice.detachedHead=false clone --single-branch --branch $SHNG_VER_CORE \
    https://github.com/smarthomeNG/smarthome.git .; \
  git -c advice.detachedHead=false clone --single-branch --branch $SHNG_VER_PLGN \
    https://github.com/smarthomeNG/plugins.git plugins; \
# remove git files - not usefull inside a container
  find . -name ".git*" -print -exec rm -rf {} +; \
  find . -name ".*" -type f -print -exec rm -rf {} +; \
# remove unneccessary files - no need for doc, dev and so on inside a container
  rm -rf deprecated tests dev tools/* doc tox.ini setup.py; \
  find . -name "*.md" -print -exec rm -rf {} +; \
# remove plugins if they are not running - for example GPIO is RasPi specific
  if [ "$PLGN_DEL" ]; then \
    for i in $PLGN_DEL; do rm -rf plugins/$i; done; \
  fi

### Build Stage 2 - determine requirements for SmartHomeNG ######################
FROM stage1 AS stage2

ARG PLGN_CONFLICT

RUN adduser --disabled-password --gecos "" smarthome && \
    chown -R smarthome:smarthome /usr/local/smarthome

USER smarthome
ENV PATH="/home/smarthome/.local/bin:${PATH}"

WORKDIR /usr/local/smarthome

RUN set -eux; \
  if [ "$PLGN_CONFLICT" ]; then \
    for i in $PLGN_CONFLICT; do rm -rf plugins/$i; done; \
  fi; \
  python3 bin/smarthome.py \
    --pip3_command /usr/local/bin/pip3 \
    --stop

### Build Stage 3 - build requirements for SmartHomeNG ###########################
FROM python-base AS stage3

COPY --from=stage2 /usr/local/smarthome/requirements/all.txt /requirements.txt

# Workaround for rrdtool
RUN set -eux; \
    echo "=== Vor dem Patch ==="; \
    grep -i rrd /requirements.txt || true; \
    sed -i 's/^rrdtool.*/rrdtool-bindings/' /requirements.txt; \
    echo "=== Nach dem Patch ==="; \
    grep -i rrd /requirements.txt || true

# install/update/build requirements
RUN set -eux; \
  apt-get update; apt-get install -y --no-install-recommends \
    build-essential \
    libglib2.0-dev \
    librrd-dev \
    libxml2-dev \
    libxslt1-dev \
    zlib1g-dev \
    libudev-dev \
    pkg-config; \
  rm -rf /var/lib/apt/lists/*; \
  # install python requirements
  # setuptools: imported by miflora at runtime, python images >= 3.12 no longer ship it
  python -m pip install --no-cache-dir -r /requirements.txt setuptools

### Final Stage ##################################################################
FROM python-base

# copy files into place
COPY --from=stage1 /usr/local/smarthome /usr/local/smarthome
COPY --from=stage3 /usr/local/lib /usr/local/lib

RUN set -eux; \
# add user smarthome:smarthome respectively 1000:1000
  adduser --disabled-password --gecos "" smarthome; \
# install needed tools
  apt-get update; apt-get install -y --no-install-recommends \
    gosu \
    procps \
    unzip \
    # runtime libraries of compiled python packages (checked by tests/deps.sh)
    libmagic1t64 \
    librrd8t64 \
    libxml2 \
    libxslt1.1; \
  rm -rf /var/lib/apt/lists/*; \
# prepare volumes
  PATH_SHNG="/usr/local/smarthome"; \
  PATH_CONF="/mnt/conf"; \
  PATH_DATA="/mnt/data"; \
  PATH_HTML="/mnt/html"; \
  DIRS_CONF="etc"; \
  DIRS_USER_CONF="items logics scenes functions structs"; \
  DIRS_DATA="backup restore cache db log"; \
  chmod go+rws $PATH_SHNG/requirements; \
  for i in $DIRS_USER_CONF; do \
    mkdir -p "$PATH_SHNG/etc/$i"; \
    chmod go+rw "$PATH_SHNG/etc/$i"; \
  done; \
# prepare conf
  mkdir -p $PATH_CONF; \
  for i in $DIRS_CONF; do \
    mkdir -p $PATH_SHNG/$i; \
    cp -vlr $PATH_SHNG/$i $PATH_CONF; \
    touch $PATH_CONF/$i/.not_mounted; \
  done; \
  chmod go+rw $PATH_CONF/etc; \
# prepare data
  mkdir -p $PATH_SHNG/var/run; \
  chmod go+rw $PATH_SHNG/var; \
  chmod go+rw $PATH_SHNG/var/run; \
  for i in $DIRS_DATA; do \
    mkdir -p $PATH_DATA/$i; \
    ln -vs $PATH_DATA/$i $PATH_SHNG/var/$i; \
    touch $PATH_DATA/$i/.not_mounted; \
  done; \
  chmod go+rw $PATH_DATA/log; \
  # fix for wrong log path
  ln -vs $PATH_DATA/log $PATH_SHNG/log; \
# prepare smartvisu
  mkdir -p $PATH_HTML /var/www; \
  ln -vsf $PATH_HTML /var/www/html;
  
# expose ports for cli, websocket, admin interface
EXPOSE 2323 2424 8383

# and finalize
COPY --chmod=0755 entrypoint.sh shng_wrapper.sh /
ENTRYPOINT ["/entrypoint.sh"]
CMD ["--foreground"]
