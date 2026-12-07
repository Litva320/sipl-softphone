#!/bin/zsh
set -euo pipefail

SCRIPT_DIR=${0:A:h}
PROJECT_ROOT=${SCRIPT_DIR:h}
# Имя бандла (без .app). По умолчанию SIPL; «SIPL-test» даст dist/SIPL-test.app.
APP_NAME=${1:-SIPL}
APP_BUNDLE="$PROJECT_ROOT/dist/${APP_NAME}.app"

# Полный Xcode не обязателен: если его нет, берём Command Line Tools.
if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    DEVELOPER_ROOT="/Applications/Xcode.app/Contents/Developer"
else
    DEVELOPER_ROOT="$(xcode-select -p 2>/dev/null || true)"
fi
if [[ -z "$DEVELOPER_ROOT" || ! -d "$DEVELOPER_ROOT" ]]; then
    echo "Не найдены инструменты разработчика. Установите: xcode-select --install"
    exit 1
fi

# Apple Silicon: /opt/homebrew, Intel: /usr/local.
BREW_PREFIX="$(brew --prefix 2>/dev/null || echo /opt/homebrew)"
BARESIP_ROOT="$BREW_PREFIX/opt/baresip"
LIBRE_ROOT="$BREW_PREFIX/opt/libre"

if [[ ! -x "$BARESIP_ROOT/bin/baresip" ]]; then
    echo "Не найден baresip. Установите: brew install baresip"
    exit 1
fi

cd "$PROJECT_ROOT"
DEVELOPER_DIR="$DEVELOPER_ROOT" \
CLANG_MODULE_CACHE_PATH="/private/tmp/sipl-clang-cache" \
xcrun swift build \
    --disable-sandbox \
    --configuration release \
    --cache-path .build/cache \
    --config-path .build/config \
    --security-path .build/security

# Старый бандл удаляем целиком, чтобы в нём не осталось битых файлов.
if [[ -d "$APP_BUNDLE" ]]; then
    chmod -R u+w "$APP_BUNDLE"
    rm -rf "$APP_BUNDLE"
fi

ENGINE="$APP_BUNDLE/Contents/Resources/SIPEngine"
FRAMEWORKS="$APP_BUNDLE/Contents/Frameworks"
mkdir -p \
    "$APP_BUNDLE/Contents/MacOS" \
    "$ENGINE/bin" \
    "$ENGINE/modules" \
    "$ENGINE/audio" \
    "$FRAMEWORKS"

# SIPL's audio spectrum tap is a tiny baresip audio-filter module. It is
# compiled against the installed baresip/libre headers and loaded from the
# application bundle, so the production app receives real PCM-derived bands
# without replacing the SIP engine or its audio devices.
DEVELOPER_DIR="$DEVELOPER_ROOT" xcrun clang \
    -dynamiclib -O2 -std=c11 \
    -I"$BARESIP_ROOT/include" \
    -I"$LIBRE_ROOT/include" \
    -I"$LIBRE_ROOT/include/re" \
    -Wl,-undefined,dynamic_lookup \
    -o "$ENGINE/modules/sipl_audio_tap.so" \
    "$PROJECT_ROOT/Sources/SIPEngine/sipl_audio_tap.c"

cp .build/release/SIPL "$APP_BUNDLE/Contents/MacOS/SIPL"
cp Resources/Info.plist "$APP_BUNDLE/Contents/Info.plist"
cp Resources/SIPL.icns "$APP_BUNDLE/Contents/Resources/SIPL.icns"

cp "$BARESIP_ROOT/bin/baresip" "$ENGINE/bin/baresip"
for module in menu ctrl_tcp g711 auconv auresamp vumeter coreaudio uuid stun turn ice netroam; do
    cp "$BARESIP_ROOT/lib/baresip/modules/$module.so" "$ENGINE/modules/$module.so"
done
cp "$BARESIP_ROOT/share/baresip/ringback.wav" "$ENGINE/audio/ringback.wav"
mkdir -p "$APP_BUNDLE/Contents/Resources/CallTones"
cp "$PROJECT_ROOT"/Resources/CallTones/*.wav "$APP_BUNDLE/Contents/Resources/CallTones/"
cp "$BARESIP_ROOT/LICENSE" "$ENGINE/BARESIP-LICENSE"
cp "$LIBRE_ROOT/LICENSE" "$ENGINE/LIBRE-LICENSE"

# Встраиваем все библиотеки Homebrew, от которых зависят baresip и его модули,
# и перенаправляем ссылки на них в Frameworks. Версии библиотек (libre, openssl
# и т.п.) определяются автоматически, поэтому после обновления brew скрипт
# не ломается.
typeset -A EMBEDDED
embed_deps() {
    local target="$1"
    local dep real base rp
    for dep in $(otool -L "$target" | tail -n +2 | awk '{print $1}'); do
        real=""
        if [[ "$dep" == "$BREW_PREFIX"/* ]]; then
            real=${dep:A}
        elif [[ "$dep" == @rpath/* ]]; then
            # Новые сборки baresip грузят libbaresip через @rpath — ищем её
            # в rpath'ах Homebrew самого файла.
            for rp in $(otool -l "$target" | awk '/LC_RPATH/{f=1} f&&/path /{print $2; f=0}'); do
                if [[ "$rp" == "$BREW_PREFIX"/* && -f "$rp/${dep#@rpath/}" ]]; then
                    real=${${:-$rp/${dep#@rpath/}}:A}
                    break
                fi
            done
        fi
        [[ -n "$real" ]] || continue
        base=${dep:t}
        if [[ -z "${EMBEDDED[$base]:-}" ]]; then
            EMBEDDED[$base]=1
            cp "$real" "$FRAMEWORKS/$base"
            chmod u+w "$FRAMEWORKS/$base"
            install_name_tool -id "@rpath/$base" "$FRAMEWORKS/$base"
            embed_deps "$FRAMEWORKS/$base"
        fi
        install_name_tool -change "$dep" "@rpath/$base" "$target"
    done
    # Убираем rpath'ы, ведущие в Homebrew.
    for rp in $(otool -l "$target" | awk '/LC_RPATH/{f=1} f&&/path /{print $2; f=0}'); do
        [[ "$rp" == "$BREW_PREFIX"/* ]] && install_name_tool -delete_rpath "$rp" "$target" 2>/dev/null || true
    done
}

chmod u+w "$ENGINE/bin/baresip" "$ENGINE"/modules/*.so
embed_deps "$ENGINE/bin/baresip"
install_name_tool -add_rpath "@executable_path/../../../Frameworks" "$ENGINE/bin/baresip" 2>/dev/null || true
for so in "$ENGINE"/modules/*.so; do
    embed_deps "$so"
    install_name_tool -add_rpath "@loader_path/../../../Frameworks" "$so" 2>/dev/null || true
done
for lib in "$FRAMEWORKS"/*.dylib; do
    install_name_tool -add_rpath "@loader_path" "$lib" 2>/dev/null || true
done

# Права на запуск задаём явно: при копировании/архивации они теряются.
chmod 755 "$APP_BUNDLE/Contents/MacOS/SIPL" "$ENGINE/bin/baresip"

find "$FRAMEWORKS" "$ENGINE/modules" -type f -exec codesign --force --sign - {} \;
codesign --force --sign - "$ENGINE/bin/baresip"
codesign --force --deep --sign - "$APP_BUNDLE"

# Проверка: ядро должно запускаться и не ссылаться на Homebrew.
if otool -L "$ENGINE/bin/baresip" "$FRAMEWORKS"/*.dylib "$ENGINE"/modules/*.so | grep -q "$BREW_PREFIX/"; then
    echo "Внимание: в бандле остались ссылки на Homebrew:"
    otool -L "$ENGINE/bin/baresip" "$FRAMEWORKS"/*.dylib "$ENGINE"/modules/*.so | grep "$BREW_PREFIX/"
fi
[[ "$("$ENGINE/bin/baresip" -h 2>&1 || true)" == baresip\ v* ]] || echo "Внимание: встроенный baresip не запустился"

echo "Готово: $APP_BUNDLE"
