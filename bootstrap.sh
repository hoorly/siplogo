#!/bin/sh

set -e # Останавливать скрипт при любой ошибке

mkdir -p ~/pjsip_build/downloads
rm -rf ~/pjsip_build/src ~/pjsip_build/dist
mkdir -p ~/pjsip_build/src
mkdir -p ~/pjsip_build/dist/include/wels
mkdir -p ~/pjsip_build/dist/lib

export DOWNLOADS_DIR=~/pjsip_build/downloads
export SRC_DIR=~/pjsip_build/src
export DIST_DIR=~/pjsip_build/dist
export MACOSX_DEPLOYMENT_TARGET=11.0
export CFLAGS="-fPIC -mmacosx-version-min=11.0"
export CXXFLAGS="-fPIC -mmacosx-version-min=11.0"
export LDFLAGS="-mmacosx-version-min=11.0"
cd ~/pjsip_build


# Собираем MbedTLS (TLS/SRTP)
MBED_VER="3.6.3"
MBED_TAR="$DOWNLOADS_DIR/mbedtls-$MBED_VER.tar.bz2"
MBED_URL="https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-${MBED_VER}/mbedtls-${MBED_VER}.tar.bz2"

if [ ! -f "$MBED_TAR" ]; then
    echo "Скачиваю MbedTLS v$MBED_VER..."
    curl -fL "$MBED_URL" -o "$MBED_TAR"
else
    echo "Архив MbedTLS v$MBED_VER уже скачан"
fi

# Удаляем старую сборку
rm -rf "$SRC_DIR/mbedtls-$MBED_VER"
tar -xjf "$MBED_TAR" -C "$SRC_DIR"
cd "$SRC_DIR/mbedtls-$MBED_VER"

mkdir build && cd build
cmake .. -DCMAKE_INSTALL_PREFIX="$DIST_DIR" \
         -DUSE_STATIC_MBEDTLS_LIBRARY=ON \
         -DUSE_SHARED_MBEDTLS_LIBRARY=OFF \
         -DENABLE_TESTING=OFF \
         -DENABLE_PROGRAMS=OFF \
         -DCMAKE_OSX_DEPLOYMENT_TARGET=${MACOSX_DEPLOYMENT_TARGET} \
         -DCMAKE_POSITION_INDEPENDENT_CODE=ON

make -j$(sysctl -n hw.ncpu)
make install

echo "Готово! Проверяем результат:"
ls -lh "$DIST_DIR/lib/libmbed"*.a "$DIST_DIR/include/mbedtls/"

# Сборка OpenH264
OPENH264_VER="2.7.0"
OPENH264_TAR="$DOWNLOADS_DIR/openh264-$OPENH264_VER.tar.gz"
OPENH264_URL="https://github.com/cisco/openh264/archive/refs/tags/v${OPENH264_VER}.tar.gz"

if [ ! -f "$OPENH264_TAR" ]; then
    echo "Скачиваю OpenH264 v$OPENH264_VER..."
    curl -L "$OPENH264_URL" -o "$OPENH264_TAR"
else
    echo "Архив OpenH264 v$OPENH264_VER уже скачан"
fi

# Удаляем старую сборку
rm -rf "$SRC_DIR/openh264-$OPENH264_VER"
tar -xzf "$OPENH264_TAR" -C "$SRC_DIR"
cd "$SRC_DIR/openh264-$OPENH264_VER"

# Сборка статической библиотеки и ручная установка в dist
make -j$(sysctl -n hw.ncpu) OS=darwin ARCH=$(uname -m) libopenh264.a

cp libopenh264.a "$DIST_DIR/lib/"
cp codec/api/wels/*.h "$DIST_DIR/include/wels/"

echo "Готово! Проверяем результат:"
ls -lh "$DIST_DIR/lib/libopenh264.a" "$DIST_DIR/include/wels/"


# Сборка libvpx
VPX_VER="1.17.0"
VPX_TAR="$DOWNLOADS_DIR/libvpx-$VPX_VER.tar.gz"
VPX_URL="https://github.com/webmproject/libvpx/archive/refs/tags/v${VPX_VER}.tar.gz"

if [ ! -f "$VPX_TAR" ]; then
    echo "Скачиваю libvpx v$VPX_VER..."
    curl -L "$VPX_URL" -o "$VPX_TAR"
else
    echo "Архив libvpx v$VPX_VER уже скачан"
fi

# Удаляем старую сборку
rm -rf "$SRC_DIR/libvpx-$VPX_VER"
tar -xzf "$VPX_TAR" -C "$SRC_DIR"
cd "$SRC_DIR/libvpx-$VPX_VER"

# Определяем архитектуру
if [ "$(uname -m)" = "arm64" ]; then
    VPX_TARGET="arm64-darwin20-gcc"
else
    VPX_TARGET="x86_64-darwin20-gcc"
fi

# Конфигурируем под статическую сборку и ставим в dist
./configure --prefix="$DIST_DIR" \
            --target=$VPX_TARGET \
            --enable-static \
            --disable-shared \
            --disable-examples \
            --disable-tools \
            --disable-docs \
            --disable-unit-tests \
            --enable-pic

make -j$(sysctl -n hw.ncpu)
make install

echo "Готово! Проверяем результат:"
ls -lh "$DIST_DIR/lib/libvpx.a" "$DIST_DIR/include/vpx/"


# Сборка SDL2
SDL_VER="2.32.10"
SDL_TAR="$DOWNLOADS_DIR/SDL-$SDL_VER.tar.gz"
SDL_URL="https://github.com/libsdl-org/SDL/archive/refs/tags/release-${SDL_VER}.tar.gz"

if [ ! -f "$SDL_TAR" ]; then
    echo "Скачиваю SDL2 v$SDL_VER..."
    curl -L "$SDL_URL" -o "$SDL_TAR"
else
    echo "Архив SDL2 v$SDL_VER уже скачан"
fi

# Удаляем старую сборку
rm -rf "$SRC_DIR/SDL-release-$SDL_VER"
tar -xzf "$SDL_TAR" -C "$SRC_DIR"
cd "$SRC_DIR/SDL-release-$SDL_VER" # какого-то хуя не SDL2 префикс, а SDL

# Сборка через CMake в статическую библиотеку
mkdir build && cd build
cmake .. -DCMAKE_INSTALL_PREFIX="$DIST_DIR" \
         -DBUILD_SHARED_LIBS=OFF \
         -DSDL_STATIC=ON \
         -DSDL_SHARED=OFF \
         -DSDL_TEST=OFF \
         -DCMAKE_OSX_DEPLOYMENT_TARGET=${MACOSX_DEPLOYMENT_TARGET} \
         -DCMAKE_POSITION_INDEPENDENT_CODE=ON

make -j$(sysctl -n hw.ncpu)
make install

# На всякий случай, удаляем динамические библиотеки SDL2
rm -f "$DIST_DIR/lib/libSDL2"*.dylib

echo "Готово! Проверяем результат:"
ls -lh "$DIST_DIR/lib/libSDL2"*.a "$DIST_DIR/include/SDL2/"


# Удаляем динамические либы и лишние main/test статические либы SDL2
rm -f "$DIST_DIR/lib/libSDL2"*.dylib "$DIST_DIR/lib/libSDL2main.a" "$DIST_DIR/lib/libSDL2_test.a"


# Сборка PJSIP
PJSIP_VER="2.18"
PJSIP_TAR="$DOWNLOADS_DIR/pjsip-$PJSIP_VER.tar.gz"
PJSIP_URL="https://github.com/pjsip/pjproject/archive/refs/tags/${PJSIP_VER}.tar.gz"

if [ ! -f "$PJSIP_TAR" ]; then
    echo "Скачиваю PJSIP v$PJSIP_VER..."
    curl -L "$PJSIP_URL" -o "$PJSIP_TAR"
else
    echo "Архив PJSIP v$PJSIP_VER уже скачан"
fi

# Удаляем старую сборку
rm -rf "$SRC_DIR/pjproject-$PJSIP_VER"
tar -xzf "$PJSIP_TAR" -C "$SRC_DIR"
cd "$SRC_DIR/pjproject-$PJSIP_VER"

# Ставим наш dist/bin в начало PATH, чтобы pjsip нашел наш sdl2-config
export PATH="$DIST_DIR/bin:$PATH"

# Создадим пустой config_site.h
touch pjlib/include/pj/config_site.h

# Явно включаем видео в config_site.h
cat <<EOF > pjlib/include/pj/config_site.h
#define PJMEDIA_HAS_VIDEO 1
#define PJMEDIA_HAS_OPENH264_CODEC 1
#define PJMEDIA_HAS_VPX_CODEC 1
#define PJMEDIA_VIDEO_DEV_HAS_SDL 1
#define PJMEDIA_VIDEO_DEV_HAS_DARWIN 1
EOF

./configure --prefix="$DIST_DIR" \
            --disable-ffmpeg \
            --disable-gnutls \
            --enable-video \
            --with-mbedtls="$DIST_DIR" \
            --with-openh264="$DIST_DIR" \
            --with-vpx="$DIST_DIR" \
            --with-sdl="$DIST_DIR"

# Компиляция и установка в dist
make dep
make -j$(sysctl -n hw.ncpu)
make install


# Объединяем ВСЕ .a файлы (сам pjsip + openh264 + libvpx + SDL2) в один
#libtool -static -o "$DIST_DIR/libpjsip_complete.a" "$DIST_DIR/lib/"*.a
find "$DIST_DIR/lib" -maxdepth 1 -type f -name "*.a" | xargs libtool -static -o "$DIST_DIR/libpjsip_complete.a"

echo "Готово! Проверяем результат:"
ls -lh "$DIST_DIR/libpjsip_complete.a"
otool -L "$SRC_DIR/pjproject-${PJSIP_VER}/pjsip-apps/bin/pjsua-"* | grep -v "/System/" | grep -v "/usr/lib/"


# Упаковка в PJSIP.xcframework для Flutter (dart:ffi)
FW_DIR="$DIST_DIR/PJSIP.framework"
mkdir -p "$FW_DIR/Versions/A/Headers"
mkdir -p "$FW_DIR/Versions/A/Resources"

# Копируем все заголовки
cp -R "$DIST_DIR/include/"* "$FW_DIR/Versions/A/Headers/"

# Создаем стандартные симлинки
ln -s A "$FW_DIR/Versions/Current"
ln -s Versions/Current/Headers "$FW_DIR/Headers"
ln -s Versions/Current/Resources "$FW_DIR/Resources"
ln -s Versions/Current/PJSIP "$FW_DIR/PJSIP"

# Создаем Info.plist для фреймворка
cat <<EOF > "$FW_DIR/Versions/A/Resources/Info.plist"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://apple.com">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>PJSIP</string>
    <key>CFBundleIdentifier</key>
    <string>org.pjsip.PJSIP</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>PJSIP</string>
    <key>CFBundlePackageType</key>
    <string>FMWK</string>
    <key>CFBundleShortVersionString</key>
    <string>${PJSIP_VER}</string>
    <key>CFBundleVersion</key>
    <string>${PJSIP_VER}</string>
    <key>MinimumOSVersion</key>
    <string>${MACOSX_DEPLOYMENT_TARGET}</string>
</dict>
</plist>
EOF

# Компилируем динамический бинарник фреймворка из статического бандла
clang++ -dynamiclib \
  -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET} \
  -install_name @rpath/PJSIP.framework/Versions/A/PJSIP \
  -Wl,-force_load,"$DIST_DIR/libpjsip_complete.a" \
  -framework AudioToolbox \
  -framework CoreAudio \
  -framework CoreServices \
  -framework CoreVideo \
  -framework CoreMedia \
  -framework VideoToolbox \
  -framework AVFoundation \
  -framework Security \
  -framework Cocoa \
  -framework IOKit \
  -framework ForceFeedback \
  -framework Carbon \
  -framework CoreHaptics \
  -framework GameController \
  -framework Metal \
  -framework MetalKit \
  -liconv -lz \
  -o "$FW_DIR/Versions/A/PJSIP"

xcodebuild -create-xcframework \
  -framework "$FW_DIR" \
  -output "$DIST_DIR/PJSIP.xcframework"

echo "=========================================="
echo "СБОРКА УСПЕШНО ЗАВЕРШЕНА!"
echo "Итоговый артефакт: $DIST_DIR/PJSIP.xcframework"

echo "Проверяем зависимости фреймворка:"
otool -L "$FW_DIR/Versions/A/PJSIP" | grep -v "/System/" | grep -v "/usr/lib/"
