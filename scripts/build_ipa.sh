#!/usr/bin/env bash
set -e

#
#  build_ipa.sh
#  Anilibria / AniLiberty iOS
#

SCRIPT_DIR=$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )
PROJECT_ROOT="$SCRIPT_DIR/.."
cd "$PROJECT_ROOT"

APP_NAME="AniLiberty"
SCHEME="AniLiberty"

# Check if Xcode is active
if ! command -v xcodebuild &> /dev/null || ! xcodebuild -version &> /dev/null; then
    echo "⚠️  xcodebuild не настроен или указывает на Command Line Tools."

    # Try common Xcode locations (prioritize Xcode 16+)
    POSSIBLE_XCODES=(
        "/Applications/Xcode_16.2.app"
        "/Applications/Xcode_16.1.app"
        "/Applications/Xcode_16.0.app"
        "/Applications/Xcode.app"
        "/Applications/Xcode-beta.app"
        "$HOME/Applications/Xcode.app"
    )

    FOUND_XCODE=""
    for XCODE_PATH in "${POSSIBLE_XCODES[@]}"; do
        if [ -d "$XCODE_PATH/Contents/Developer" ]; then
            FOUND_XCODE="$XCODE_PATH"
            break
        fi
    done

    if [ -n "$FOUND_XCODE" ]; then
        echo "✅ Найден Xcode: $FOUND_XCODE"
        export DEVELOPER_DIR="$FOUND_XCODE/Contents/Developer"
    else
        echo "❌ Xcode.app не найден в стандартных папках."
        echo "   Для сборки iOS .ipa пакета требуется установленный Xcode."
        echo "   Если Xcode установлен по другому пути, выполните:"
        echo "   sudo xcode-select -s /путь/к/Xcode.app/Contents/Developer"
        exit 1
    fi
fi

echo "ℹ️  Используется версия Xcode:"
xcodebuild -version

BUILD_DIR="$PROJECT_ROOT/Build"
PRODUCTS_DIR="$BUILD_DIR/Build/Products/Release-iphoneos"
APP_BUNDLE="$PRODUCTS_DIR/$APP_NAME.app"
OUTPUT_DIR="$PROJECT_ROOT/dist"
IPA_OUTPUT="$OUTPUT_DIR/${APP_NAME}.ipa"

echo "🔨 Начинаем сборку $APP_NAME для iOS (arm64)..."

# Сохраняем продукты для инкрементальной сборки. SwiftPM запускается вместе со сборкой.
mkdir -p "$OUTPUT_DIR"

# Сборка проекта
echo "🚀 Сборка проекта..."
xcodebuild \
    -project Anilibria.xcodeproj \
    -scheme "$SCHEME" \
    -destination "generic/platform=iOS" \
    -configuration Release \
    -derivedDataPath "$BUILD_DIR" \
    -skipPackageUpdates \
    ARCHS="arm64" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY=""

if [ ! -d "$APP_BUNDLE" ]; then
    echo "❌ Не найдено Release-приложение для iOS в $APP_BUNDLE"
    exit 1
fi

echo "📦 Упаковка в .ipa..."
STAGING_DIR=$(mktemp -d "$BUILD_DIR/ipa.XXXXXX")
trap 'rm -r -- "$STAGING_DIR"' EXIT
mkdir "$STAGING_DIR/Payload"
ditto "$APP_BUNDLE" "$STAGING_DIR/Payload/$APP_NAME.app"
(cd "$STAGING_DIR" && zip -qry "$APP_NAME.ipa" Payload)
mv "$STAGING_DIR/$APP_NAME.ipa" "$IPA_OUTPUT"

echo "🎉 Успешно собран .ipa:"
echo "   Путь: $IPA_OUTPUT"
ls -lh "$IPA_OUTPUT"
