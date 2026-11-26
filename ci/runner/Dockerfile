# The self-hosted GitHub Actions runner that builds Modulo's releases on a
# Linux machine of your own, such as a NAS: GitHub's runner image, with all
# that the server, the Linux app and the Android app need to build, so that
# a job installs nothing. See docs/releasing.md.
#
# Build it on the machine it runs on, from this folder:
#
#     docker build -t modulo-runner:2.338.2 ci/runner

# GitHub's runner. It updates itself when GitHub asks it to; a newer image
# only saves it doing so after each restart.
ARG RUNNER_VERSION=2.338.2
# The app's Flutter release, and the Android parts its Gradle build uses.
ARG FLUTTER_VERSION=3.50.0
ARG ANDROID_CMDLINE_TOOLS=16111833
ARG ANDROID_CMDLINE_TOOLS_SHA1=e025545c62a8e64c7559119566a569fb1dec5f60
ARG ANDROID_PLATFORM=android-36
ARG ANDROID_BUILD_TOOLS=36.0.0
ARG ANDROID_NDK=28.2.13676358
# buildctl, to have the BuildKit beside the runner build the server's image:
# the runner itself has no Docker daemon, and no way into the host's.
ARG BUILDKIT_VERSION=v0.35.0
ARG BUILDKIT_SHA256=37b3befbed28fb72a44d72bf42362c268610386c42feafa27cb45ee0b531369c

FROM ghcr.io/actions/actions-runner:${RUNNER_VERSION}
ARG FLUTTER_VERSION
ARG ANDROID_CMDLINE_TOOLS
ARG ANDROID_CMDLINE_TOOLS_SHA1
ARG ANDROID_PLATFORM
ARG ANDROID_BUILD_TOOLS
ARG ANDROID_NDK
ARG BUILDKIT_VERSION
ARG BUILDKIT_SHA256

USER root
SHELL ["/bin/bash", "-o", "pipefail", "-c"]

# Compilers and build tools; the Linux app's libraries (GTK, libmpv, the
# Secret Service); Java for Gradle; and what the workflow's steps use.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      build-essential clang cmake ninja-build pkg-config \
      libgtk-3-dev libmpv-dev libsecret-1-dev liblzma-dev \
      openjdk-21-jdk-headless \
      ca-certificates curl file git gnupg jq unzip xz-utils zip \
 && rm -rf /var/lib/apt/lists/*

# The GitHub CLI, from GitHub's own package repository, to make releases.
RUN curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /usr/share/keyrings/githubcli-archive-keyring.gpg \
 && echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends gh \
 && rm -rf /var/lib/apt/lists/*

RUN curl -fsSL -o /tmp/buildkit.tar.gz \
      "https://github.com/moby/buildkit/releases/download/${BUILDKIT_VERSION}/buildkit-${BUILDKIT_VERSION}.linux-amd64.tar.gz" \
 && echo "${BUILDKIT_SHA256}  /tmp/buildkit.tar.gz" | sha256sum --check --strict - \
 && tar -xzf /tmp/buildkit.tar.gz -C /usr/local bin/buildctl \
 && rm /tmp/buildkit.tar.gz

# Everything below belongs to the runner's user, who updates it as it goes:
# Rust's crates, Flutter's own cache, the Android SDK's licenses and parts.
RUN install -d -o runner -g runner /opt/rust /opt/flutter /opt/android-sdk /state /work
USER runner
ENV RUSTUP_HOME=/opt/rust/rustup \
    CARGO_HOME=/opt/rust/cargo \
    ANDROID_HOME=/opt/android-sdk \
    ANDROID_SDK_ROOT=/opt/android-sdk \
    JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64 \
    FLUTTER_SUPPRESS_ANALYTICS=true
ENV PATH=/opt/rust/cargo/bin:/opt/flutter/bin:/opt/android-sdk/cmdline-tools/latest/bin:/opt/android-sdk/platform-tools:${PATH}

# Rust, with the targets the Android app's Rust bridge is built for.
RUN curl -fsSL https://sh.rustup.rs | sh -s -- -y --no-modify-path --profile minimal \
      --default-toolchain stable \
 && rustup target add aarch64-linux-android armv7-linux-androideabi x86_64-linux-android

RUN git clone --depth 1 --branch "${FLUTTER_VERSION}" https://github.com/flutter/flutter.git /opt/flutter \
 && flutter --disable-analytics >/dev/null \
 && flutter config --no-cli-animations >/dev/null \
 && flutter precache --linux --android --web --no-ios --no-macos --no-windows --no-fuchsia

RUN mkdir -p /opt/android-sdk/cmdline-tools \
 && curl -fsSL -o /tmp/tools.zip \
      "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS}_latest.zip" \
 && echo "${ANDROID_CMDLINE_TOOLS_SHA1}  /tmp/tools.zip" | sha1sum --check --strict - \
 && unzip -q /tmp/tools.zip -d /opt/android-sdk/cmdline-tools \
 && mv /opt/android-sdk/cmdline-tools/cmdline-tools /opt/android-sdk/cmdline-tools/latest \
 && rm /tmp/tools.zip \
 && (yes || true) | sdkmanager --licenses >/dev/null \
 && sdkmanager --install "platform-tools" "platforms;${ANDROID_PLATFORM}" \
      "build-tools;${ANDROID_BUILD_TOOLS}" "ndk;${ANDROID_NDK}" >/dev/null \
 && flutter config --android-sdk /opt/android-sdk >/dev/null

# ffmpeg, which the server's tests decode Opus with to measure loudness.
USER root
RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg \
 && rm -rf /var/lib/apt/lists/*
USER runner

COPY --chmod=755 modulo-runner /usr/local/bin/modulo-runner
WORKDIR /home/runner
ENTRYPOINT ["/usr/local/bin/modulo-runner"]
CMD ["run"]
