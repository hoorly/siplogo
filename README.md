# siplogo

Voip softphone

TODO: настроить TLS-транспорт (MbedTLS) в initAndStart()

# Сборка dmg
```
brew install create-dmg
flutter build macos --release

rm -f build/macos/Build/Products/Release/siplogo.dmg && \
create-dmg \
--volname "Установка SIPLOGO" \
--volicon "macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_64.png" \
--window-pos 200 120 \
--window-size 600 400 \
--icon-size 100 \
--icon "siplogo.app" 175 190 \
--app-drop-link 425 190 \
"build/macos/Build/Products/Release/siplogo.dmg" \
"build/macos/Build/Products/Release/siplogo.app"
```

# Статическая линковка сборки pjsip

ВНИМАНИЕ: этот шаг уже сделан и результаты сборки уже есть в macos/Frameworks,
поэтому можно сразу переходить к пункту ниже, к подключению в Xcode фреймворка

для полной сборки фреймворка под mac os:
```
./bootstrap.sh
```
все будет в ~/pjsip_build

Динамические библиотеки (.dylib) вызывают ошибки Library not loaded
из-за жестко прописанных путей (install_name)
и строгих требований Apple к подписи кода (Code Signing)

Поэтому, собираем статические библиотеки (.a) в единый .xcframework

Создаем xframework
Есть важный технический нюанс для dart:ffi (ffigen):
• Если упаковать в XCFramework статическую библиотеку (.a),
  то на macOS при сборке релиза линковщик вырежет функции PJSIP,
  так как в Swift/Obj-C коде на них нет прямых вызовов
  (их ищет в рантайме dart:ffi).
• Поэтому для dart:ffi делаем из libpjsip_complete.a
  динамический фреймворк (PJSIP.framework)
  с флагом -all_load (чтобы сохранить все C-символы для Dart)
  и заворачиваем его в PJSIP.xcframework

Фреймворк копируем в папку macos
mkdir -p macos/Frameworks
cp -R ~/pjsip_build/dist/PJSIP.xcframework macos/Frameworks/


# Подключение фреймворка в Xcode

ВНИМАНИЕ: этот шаг уже выполнен, можно проверить, что все выставлено

1. Откройте macos/Runner.xcworkspace в Xcode.
2. В левой панели выберите синий значок проекта Runner ->
   в центральной части выберите таргет Runner -> вкладка General.
3. Прокрутите до блока Frameworks, Libraries, and Embedded Content.
4. Перетащите macos/Frameworks/PJSIP.xcframework
   из Finder в этот список (или нажмите + -> Add Other... -> Add Files...).
5. В колонке Embed напротив PJSIP.xcframework 
   обязательно выберите Embed & Sign

# Генерация биндингов

ВНИМАНИЕ: этот шаг выполнен, биндинги в репозитории

```
SDKROOT=$(xcrun --sdk macosx --show-sdk-path) dart run ffigen --config ffigen.yaml
```
