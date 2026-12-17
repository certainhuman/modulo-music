#!/usr/bin/env bash
# Builds libmpv.so.2 for the Linux app, run by ../libmpv-linux.sh in an
# AlmaLinux 9 container: glibc 2.34, the oldest the app runs on. It is mpv
# with an FFmpeg cut down to the audio Modulo plays, and with mpv's other
# libraries linked in. It reads files and plain HTTP: the app fetches from
# the server itself and hands libmpv a loopback address (see
# app/lib/playback/stream_proxy.dart), so it needs no TLS.
#
# Beyond glibc and libstdc++ it needs only what a desktop with GTK 3 has:
# zlib, FreeType, FriBidi and HarfBuzz (for libass, which mpv requires),
# and the sound system's libraries, PulseAudio's and ALSA's. The check at
# the end fails the build if that changes.
#
# Writes libmpv.so.2 and licenses/ to the folder given, owned by $OWNER,
# once it has played the audio files in /fixtures (the repository's
# fixtures/audio) with check.py, from disk and over HTTP.
set -euo pipefail

dest=$1
work=$(mktemp -d)
out=$work/out
prefix=$work/prefix
jobs=$(nproc)

ffmpeg_version=9.1
ffmpeg_sha256=1a4d394ae63d190a526cd052eb4415c156b5c5e2df37efab41a7de0b8fde2433
libass_version=0.17.5
libass_sha256=2dca25c0e0c837ddf00b52011b3f82cac1e4ddd3ad018227806b0c2288864acc
libplacebo_tag=v7.387.0
libplacebo_commit=275f7dea27924cdd34ab2e6c20e448b6bc4fab65
mpv_tag=v0.42.0
mpv_commit=b0841e8c4d156b8403dc1876c4cbd9011eb583f3

# The audio Modulo may be given: what the server stores as it was added,
# what it streams at lower bitrates (Opus), and what sources stream.
decoders=aac,aac_fixed,aac_latm,ac3,ac3_fixed,adpcm_ima_wav,adpcm_ms,alac,als,ape,dca,\
dsd_lsbf,dsd_lsbf_planar,dsd_msbf,dsd_msbf_planar,eac3,flac,mlp,mp1,mp1float,mp2,mp2float,\
mp3,mp3adu,mp3adufloat,mp3float,mp3on4,mp3on4float,mpc7,mpc8,opus,pcm_alaw,pcm_f32be,\
pcm_f32le,pcm_f64be,pcm_f64le,pcm_mulaw,pcm_s16be,pcm_s16be_planar,pcm_s16le,\
pcm_s16le_planar,pcm_s24be,pcm_s24le,pcm_s24le_planar,pcm_s32be,pcm_s32le,\
pcm_s32le_planar,pcm_s8,pcm_s8_planar,pcm_u16be,pcm_u16le,pcm_u24be,pcm_u24le,pcm_u32be,\
pcm_u32le,pcm_u8,truehd,tta,vorbis,wavpack,wmalossless,wmapro,wmav1,wmav2
demuxers=aac,ac3,aiff,ape,asf,caf,dsf,dts,eac3,flac,hls,matroska,mov,mp3,mpc,mpc8,mpegts,\
ogg,truehd,tta,w64,wav,wv
parsers=aac,aac_latm,ac3,dca,flac,mlp,mpegaudio,opus,vorbis
protocols=data,file,http,pipe,tcp
filters=aformat,anull,aresample,atrim,volume

# What libmpv.so.2 may link to.
allowed='^(libc|libm|libdl|libpthread|librt|libstdc\+\+|libgcc_s|ld-linux-.*|libz|libfreetype|libfribidi|libharfbuzz|libpulse|libasound)\.so'

echo "::group::Build tools"
dnf -y -q install dnf-plugins-core
dnf config-manager --set-enabled crb
dnf -y -q install gcc gcc-c++ make nasm pkgconf-pkg-config git xz diffutils \
  binutils python3 python3-pip \
  zlib-devel freetype-devel fribidi-devel harfbuzz-devel pulseaudio-libs-devel alsa-lib-devel
python3 -m pip install -q meson==1.11.2 ninja==1.13.2 jinja2==3.1.6
echo "::endgroup::"

fetch() { # url sha256 file
  curl -fsSL --retry 3 -o "$work/$3" "$1"
  echo "$2  $work/$3" | sha256sum -c --quiet -
}
clone() { # url tag commit folder
  git -c advice.detachedHead=false clone -q --depth 1 --branch "$2" \
    --recurse-submodules --shallow-submodules "$1" "$work/$4"
  if [ "$(git -C "$work/$4" rev-parse HEAD)" != "$3" ]; then
    echo "$1 $2 is not $3." >&2
    exit 1
  fi
}

echo "::group::Sources"
fetch "https://ffmpeg.org/releases/ffmpeg-$ffmpeg_version.tar.xz" "$ffmpeg_sha256" ffmpeg.tar.xz
fetch "https://github.com/libass/libass/releases/download/$libass_version/libass-$libass_version.tar.xz" \
  "$libass_sha256" libass.tar.xz
clone https://github.com/haasn/libplacebo.git "$libplacebo_tag" "$libplacebo_commit" libplacebo
clone https://github.com/mpv-player/mpv.git "$mpv_tag" "$mpv_commit" mpv
tar -xJf "$work/ffmpeg.tar.xz" -C "$work"
tar -xJf "$work/libass.tar.xz" -C "$work"
echo "::endgroup::"

export PKG_CONFIG_PATH="$prefix/lib/pkgconfig"
export CFLAGS="-O2 -fPIC" CXXFLAGS="-O2 -fPIC"

echo "::group::FFmpeg"
(
  cd "$work/ffmpeg-$ffmpeg_version"
  ./configure --prefix="$prefix" --libdir="$prefix/lib" \
    --enable-static --disable-shared --enable-pic \
    --disable-autodetect --disable-programs --disable-doc --disable-debug \
    --disable-avdevice --disable-everything --enable-zlib \
    --enable-decoder="$decoders" --enable-demuxer="$demuxers" --enable-parser="$parsers" \
    --enable-protocol="$protocols" --enable-filter="$filters" \
    --extra-cflags="-I$prefix/include" --extra-ldflags="-L$prefix/lib" >"$work/ffmpeg-configure.log"
  grep -i 'warning' "$work/ffmpeg-configure.log" || true
  make -j "$jobs" >/dev/null
  make install >/dev/null
)
echo "::endgroup::"

echo "::group::libplacebo"
meson setup "$work/libplacebo-build" "$work/libplacebo" --prefix="$prefix" --libdir=lib \
  --buildtype=release -Ddefault_library=static -Dauto_features=disabled \
  -Ddemos=false -Dtests=false -Dbench=false -Dfuzz=false >/dev/null
ninja -C "$work/libplacebo-build" install >/dev/null
echo "::endgroup::"

echo "::group::libass"
(
  cd "$work/libass-$libass_version"
  ./configure --prefix="$prefix" --libdir="$prefix/lib" --disable-shared --enable-static \
    --with-pic --disable-fontconfig --disable-require-system-font-provider \
    --disable-libunibreak >/dev/null
  make -j "$jobs" >/dev/null
  make install >/dev/null
)
echo "::endgroup::"

echo "::group::mpv"
# The static libraries' symbols stay inside libmpv, where they can't meet
# another copy of FFmpeg loaded into the same process. libplacebo has C++
# in it, which needs libstdc++, and a symbol left undefined fails the
# link rather than the loading.
LDFLAGS="-Wl,--exclude-libs,ALL -Wl,--no-undefined -Wl,--push-state,--no-as-needed -lstdc++ -Wl,--pop-state" \
  meson setup "$work/mpv-build" "$work/mpv" \
  --prefix="$prefix" --libdir=lib --buildtype=release \
  -Dprefer_static=true -Ddefault_library=shared -Dauto_features=disabled \
  -Dgpl=false -Dcplayer=false -Dlibmpv=true -Dbuild-date=false -Dtests=false \
  -Dgl=disabled -Dmanpage-build=disabled \
  -Diconv=enabled -Dzlib=enabled -Dpulse=enabled -Dalsa=enabled >"$work/mpv-setup.log" \
  || { cat "$work/mpv-setup.log"; exit 1; }
ninja -C "$work/mpv-build" >/dev/null
echo "::endgroup::"

lib=$(readlink -f "$work/mpv-build/libmpv.so.2")
mkdir -p "$out/licenses"
strip --strip-unneeded -o "$out/libmpv.so.2" "$lib"

echo "::group::Licenses"
copy_license() { # name files...
  mkdir -p "$out/licenses/$1"
  local name=$1
  shift
  cp "$@" "$out/licenses/$name/"
}
copy_license mpv "$work/mpv/LICENSE.LGPL" "$work/mpv/Copyright"
copy_license ffmpeg "$work/ffmpeg-$ffmpeg_version/COPYING.LGPLv2.1" "$work/ffmpeg-$ffmpeg_version/LICENSE.md"
copy_license libplacebo "$work/libplacebo/LICENSE"
copy_license libass "$work/libass-$libass_version/COPYING"
cat >"$out/licenses/README" <<EOF
libmpv.so.2 is built from these, unchanged, by ci/libmpv-linux/build.sh
in Modulo's repository, which also names how each was configured:

mpv $mpv_tag ($mpv_commit), https://github.com/mpv-player/mpv
FFmpeg $ffmpeg_version, https://ffmpeg.org/releases/ffmpeg-$ffmpeg_version.tar.xz
libplacebo $libplacebo_tag ($libplacebo_commit), https://github.com/haasn/libplacebo
libass $libass_version, https://github.com/libass/libass

Together they are under the GNU LGPL, version 2.1 or later. You may
replace libmpv.so.2 with another build of libmpv.
EOF
echo "::endgroup::"

# What it links to, and the newest glibc it needs.
needed=$(readelf -d "$out/libmpv.so.2" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
echo "Links to: $(echo "$needed" | tr '\n' ' ')"
unexpected=$(echo "$needed" | grep -Ev "$allowed" || true)
if [ -n "$unexpected" ]; then
  echo "libmpv.so.2 links to more than a desktop with GTK 3 has: $unexpected" >&2
  exit 1
fi
newest=$(objdump -T "$out/libmpv.so.2" | grep -o 'GLIBC_[0-9.]*' | sort -uV | tail -n 1)
echo "Needs $newest; $(du -h "$out/libmpv.so.2" | cut -f1)."
if [ "$(printf '%s\nGLIBC_2.34\n' "$newest" | sort -V | tail -n 1)" != GLIBC_2.34 ]; then
  echo "libmpv.so.2 needs $newest, newer than the app's glibc 2.34." >&2
  exit 1
fi
if objdump -T "$out/libmpv.so.2" | grep -q ' av_\| avcodec_'; then
  echo "libmpv.so.2 exports FFmpeg's symbols." >&2
  exit 1
fi

echo "::group::Plays"
# The files, and one over HTTP from loopback, as the app hands it songs.
python3 -m http.server 8765 --bind 127.0.0.1 --directory /fixtures >/dev/null 2>&1 &
server=$!
sleep 1
python3 "$(dirname "$0")/check.py" "$out/libmpv.so.2" /fixtures/* http://127.0.0.1:8765/plain.mp3
kill "$server"
echo "::endgroup::"

# Only a build that passed leaves the container.
cp -R "$out/." "$dest/"
chown -R "${OWNER:-0:0}" "$dest"
