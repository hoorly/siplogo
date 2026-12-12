import 'dart:ffi' as ffi;
import 'dart:io';

// Подключаем автоматически сгенерированные через ffigen биндинги
import 'pjsip_bindings.dart';

class PjsipMacBinder {
  late final ffi.DynamicLibrary _pjsipLib;
  late final PjsipBindings bindings;

  void loadLibrary() {
    if (!Platform.isMacOS) {
      throw UnsupportedError("Неподдерживаемая платформа");
    }

    // Путь к исполняемому файлу: .../Runner.app/Contents/MacOS/Runner
    final exePath = Platform.resolvedExecutable;
    final contentsDir = File(exePath).parent.parent.path; // .../Runner.app/Contents

    // Xcode при Embed & Sign кладет фреймворк в Frameworks/PJSIP.framework/PJSIP
    final libPath = '$contentsDir/Frameworks/PJSIP.framework/PJSIP';

    if (!File(libPath).existsSync()) {
      throw Exception(
        "Фреймворк PJSIP не найден по пути: $libPath.\n"
            "Проверьте, что PJSIP.xcframework добавлен в Xcode (Embed & Sign).",
      );
    }

    // Загружаем бинарник фреймворка в память процесса
    _pjsipLib = ffi.DynamicLibrary.open(libPath);

    // Инициализируем сгенерированный класс со всеми функциями и структурами PJSIP
    bindings = PjsipBindings(_pjsipLib);

    print("[🍏] PJSIP.framework успешно загружен в память macOS!");
  }

  void initCore() {
    // Вызываем метод напрямую из сгенерированных биндингов
    final status = bindings.pjsua_create();
    if (status == 0) {
      print("[✅] Ядро PJSIP 2.18 успешно проинициализировано внутри Flutter!");
    } else {
      print("[❌] Ошибка инициализации PJSIP. Код статуса: $status");
    }
  }

  void dispose() {
    bindings.pjsua_destroy();
  }
}