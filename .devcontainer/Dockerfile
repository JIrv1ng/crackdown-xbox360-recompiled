# The Linux release build environment: Ubuntu 20.04 (glibc 2.31) prepared by tools/setup-linux-build-env.sh, with
# clang 20, the GCC 13 runtime, CMake 3.31.8 and the SDK's build dependencies. See docs/linux.md.
#
#   docker build -f .devcontainer/Dockerfile -t crackdown-linux-build .
#   docker run --rm -it -v "$PWD:/work" -w /work crackdown-linux-build bash tools/test.sh
FROM ubuntu:20.04

COPY tools/setup-linux-build-env.sh /tmp/setup-linux-build-env.sh
RUN bash /tmp/setup-linux-build-env.sh && rm -f /tmp/setup-linux-build-env.sh \
 && apt-get install -y --no-install-recommends sudo wget file \
 && rm -rf /var/lib/apt/lists/*

# A non-root user whose UID matches a typical host user, so files written into the bind-mounted tree stay owned by it.
ARG USERNAME=dev
ARG USER_UID=1000
ARG USER_GID=1000
RUN groupadd --gid "$USER_GID" "$USERNAME" \
 && useradd --uid "$USER_UID" --gid "$USER_GID" -m -s /bin/bash "$USERNAME" \
 && echo "$USERNAME ALL=(ALL) NOPASSWD:ALL" > "/etc/sudoers.d/$USERNAME" \
 && chmod 0440 "/etc/sudoers.d/$USERNAME"

USER $USERNAME
RUN git config --global --add safe.directory '*'
WORKDIR /work
