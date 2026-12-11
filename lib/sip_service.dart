import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:ffi/ffi.dart';

import 'pjsip_bindings.dart'; // сгенерированный файл биндингов

// Глобальная ссылка на биндинги, чтобы колбэки имели к ней доступ
late PjsipBindings _pjsipGlobal;

// Глобальный ID активного звонка (-1 означает, что звонков нет)
int _activeCallId = -1;

// Флаг "микрофон выключен" и аудио-слот звонка в/conf bridge
bool _isMuted = false;
int _activeCallConfSlot = -1;

// Поток для отправки статуса регистрации в графический интерфейс
final StreamController<int> _regStatusStream =
    StreamController<int>.broadcast();
Stream<int> get sipRegistrationStatus => _regStatusStream.stream;

// ПОТОК ДЛЯ СТАТУСА ТЕКУЩЕГО ЗВОНКА
final StreamController<SipCallState> _callStateStream =
    StreamController<SipCallState>.broadcast();
Stream<SipCallState> get sipCallStateStream => _callStateStream.stream;

// Актуальное состояние звонка
SipCallState _lastCallState = SipCallState(callId: -1, isValid: false);
SipCallState get currentCallState => _lastCallState;
// Активен ли звонок прямо сейчас (есть живой call_id и звонок не сброшен).
// Используется для блокировки повторных звонков и переоткрытия экрана звонка.
bool get isCallActive => _activeCallId != -1 && !_lastCallState.isDisconnected;
void _emitCallState(SipCallState newState) {
  _lastCallState = newState;
  _callStateStream.add(newState);
}

class SipCallState {
  final int callId;
  final String state;
  // Текст как "Разговор" (_stateLabel(r.state, isIncoming))
  final int stateCode;
  // Статус звонка кодом {1..6}
  final bool isIncoming;
  final String remoteNumber;
  final String remoteName;
  // Отображаемое имя из SIP-заголовка remote_info (если прислала АТС)
  final String remoteDisplayName;
  final int lastStatusCode;
  // pjsip_status_code SIP status code
  final String lastStatusText;
  final bool hasAudio;
  final bool hasVideo;
  final bool isMuted;
  final Duration connectDuration;
  final Duration totalDuration;
  final bool isValid;

  SipCallState({
    required this.callId,
    required this.isValid,
    this.state = 'Завершен',
    this.stateCode = 0,
    this.isIncoming = false,
    this.remoteNumber = '',
    this.remoteName = '',
    this.remoteDisplayName = '',
    this.lastStatusCode = 0,
    this.lastStatusText = '',
    this.hasAudio = false,
    this.hasVideo = false,
    this.isMuted = false,
    this.connectDuration = Duration.zero,
    this.totalDuration = Duration.zero,
  });

  static SipCallState invalid(int callId) =>
      SipCallState(callId: callId, isValid: false);

  SipCallState copyWith({
    int? callId,
    String? state,
    int? stateCode,
    bool? isIncoming,
    String? remoteNumber,
    String? remoteName,
    String? remoteDisplayName,
    int? lastStatusCode,
    String? lastStatusText,
    bool? hasAudio,
    bool? hasVideo,
    bool? isMuted,
    Duration? connectDuration,
    Duration? totalDuration,
    bool? isValid,
  }) {
    return SipCallState(
      callId: callId ?? this.callId,
      state: state ?? this.state,
      stateCode: stateCode ?? this.stateCode,
      isIncoming: isIncoming ?? this.isIncoming,
      remoteNumber: remoteNumber ?? this.remoteNumber,
      remoteName: remoteName ?? this.remoteName,
      remoteDisplayName: remoteDisplayName ?? this.remoteDisplayName,
      lastStatusCode: lastStatusCode ?? this.lastStatusCode,
      lastStatusText: lastStatusText ?? this.lastStatusText,
      hasAudio: hasAudio ?? this.hasAudio,
      hasVideo: hasVideo ?? this.hasVideo,
      isMuted: isMuted ?? this.isMuted,
      connectDuration: connectDuration ?? this.connectDuration,
      totalDuration: totalDuration ?? this.totalDuration,
      isValid: isValid ?? this.isValid,
    );
  }

  bool get isEstablished =>
      stateCode == pjsip_inv_state.PJSIP_INV_STATE_CONFIRMED.value;

  bool get isDisconnected =>
      stateCode == pjsip_inv_state.PJSIP_INV_STATE_DISCONNECTED.value;

  bool get isRinging =>
      stateCode == pjsip_inv_state.PJSIP_INV_STATE_INCOMING.value;

  bool get isPending => isValid && !isDisconnected && !isEstablished;

  bool get isOngoing => hasAudio || hasVideo || isEstablished;

  String get remoteDisplay {
    final n = remoteNumber.trim();
    final name = remoteName.trim();
    if (name.isNotEmpty) return name;
    if (n.isNotEmpty) return n;
    return 'Неизвестный номер';
  }

  String get reasonFor {
    return _reasonFor(this.lastStatusCode);
  }
}

String formatDuration(Duration d, {bool includeMilliseconds = false}) {
  if (d.inSeconds == 0 && !includeMilliseconds) return "00:00";
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60);
  final sb = StringBuffer()
    ..write(m.toString().padLeft(2, '0'))
    ..write(':')
    ..write(s.toString().padLeft(2, '0'));
  if (includeMilliseconds) {
    final ms = d.inMilliseconds.remainder(1000);
    sb.write('.');
    sb.write(ms.toString().padLeft(3, '0'));
  }
  return sb.toString();
}

// pj_str_t -> Dart String
String _pjStr(pj_str_t s) {
  if (s.ptr$1 == ffi.nullptr || s.slen <= 0) return '';
  return s.ptr$1.cast<Utf8>().toDartString(length: s.slen);
}

// Извлечение номера из "sip:номер@сервер"
String _extractNumber(String uri) {
  final match = RegExp(r'sip:(.*?)@').firstMatch(uri);
  return match?.group(1) ?? uri;
}

// Извлечение отображаемого имени из заголовка вида
// '"Имя" <sip:номер@сервер>' или просто "sip:номер@сервер"
String _extractDisplayName(String uri) {
  final match = RegExp(r'^\s*"?([^"<]+)"?\s*<').firstMatch(uri);
  final name = match?.group(1)?.trim() ?? '';
  return name;
}

// Состояние звонка строкой
String _stateLabel(pjsip_inv_state state, bool isIncoming) {
  switch (state) {
    case pjsip_inv_state.PJSIP_INV_STATE_INCOMING:
      return "Входящий вызов...";
    case pjsip_inv_state.PJSIP_INV_STATE_EARLY:
      return isIncoming ? "Входящий вызов..." : "Вызываю...";
    case pjsip_inv_state.PJSIP_INV_STATE_CALLING:
      return "Вызываю...";
    case pjsip_inv_state.PJSIP_INV_STATE_CONNECTING:
    case pjsip_inv_state.PJSIP_INV_STATE_CONFIRMED:
      return "Разговор";
    default:
      return "Завершен";
  }
}

// Sip status code to reason string
String _reasonFor(int code) {
  switch (code) {
    case 401:
    case 403:
      return "Ошибка авторизации (Запрещено АТС)";
    case 404:
      return "Неверный номер (Не существует)";
    case 408:
      return "Тайм-аут (Абонент не ответил)";
    case 480:
      return "Абонент временно недоступен";
    case 486:
    case 600:
      return "Линия занята";
    case 487:
      return "Вызов отменен";
    case 603:
      return "Звонок отклонен абонентом";
    default:
      if (code >= 400 && code < 500) return "Ошибка вызова ($code)";
      if (code >= 500) return "Ошибка сервера АТС ($code)";
      return "Завершен";
  }
}

// читает pjsua_call_get_info и отдаёт Dart SipCallState
SipCallState callInfoOf(int callId) {
  final info = calloc<pjsua_call_info>();
  if (_pjsipGlobal.pjsua_call_get_info(callId, info) != 0) {
    calloc.free(info);
    return SipCallState.invalid(callId);
  }

  final r = info.ref;
  // role: PJSIP_ROLE_UAS (1) — входящий звонок, PJSIP_ROLE_UAC (0) — исходящий
  final bool isIncoming = r.role == pjsip_role_e.PJSIP_ROLE_UAS;
  // Получаем текущее состояние звонка (enum pjsip_inv_state)
  final int stateValue = r.state.value;

  bool hasAudio = false;
  bool hasVideo = false;
  for (int i = 0; i < r.media_cnt; i++) {
    final m = r.media[i];
    if (m.status != pjsua_call_media_status.PJSUA_CALL_MEDIA_ACTIVE) continue;
    if (m.type == pjmedia_type.PJMEDIA_TYPE_AUDIO) hasAudio = true;
    if (m.type == pjmedia_type.PJMEDIA_TYPE_VIDEO) hasVideo = true;
  }

  final remoteNumber = _extractNumber(_pjStr(r.remote_info));
  final remoteName = _pjStr(r.remote_contact);
  final remoteDisplayName = _extractDisplayName(_pjStr(r.remote_info));
  final lastStatusText = _pjStr(r.last_status_text);
  final connectDuration = Duration(
    seconds: r.connect_duration.sec,
    milliseconds: r.connect_duration.msec,
  );
  final totalDuration = Duration(
    seconds: r.total_duration.sec,
    milliseconds: r.total_duration.msec,
  );

  calloc.free(info);

  return SipCallState(
    callId: r.id,
    isValid: true,
    state: _stateLabel(r.state, isIncoming),
    stateCode: stateValue,
    isIncoming: isIncoming,
    remoteNumber: remoteNumber,
    remoteName: remoteName,
    remoteDisplayName: remoteDisplayName,
    lastStatusCode: r.last_statusAsInt,
    lastStatusText: lastStatusText,
    hasAudio: hasAudio,
    hasVideo: hasVideo,
    connectDuration: connectDuration,
    totalDuration: totalDuration,
  );
}

// ГЛОБАЛЬНЫЙ КОЛБЭК ДЛЯ КОММУТАЦИИ ЗВУКА В РАЗГОВОРЕ
void dartOnCallMediaState(int callId) {
  print("[🎧 PJSIP Media] Медиа-поток звонка изменился! Проверяем порты...");
  // 1. Выделяем память под структуру информации о звонке
  final callInfo = calloc<pjsua_call_info>();
  // 2. Наполняем структуру актуальными данными из ядра PJSIP
  final status = _pjsipGlobal.pjsua_call_get_info(callId, callInfo);
  if (status == 0) {
    // 3.Забираем ID аудио-слота прямо из структуры callInfo
    // ffigen маппит его как conf_slot (проверьте в биндингах, если будет ругаться, возможно conf_slot$1)
    final int callConfSlot = callInfo.ref.conf_slot;
    // В PJSIP pjsua_call_get_info может вернуть слот -1, если медиа еще не готово
    if (callConfSlot != -1) {
      print(
        "[🎧 PJSIP Media] Звонок занял аудио-слот ID: $callConfSlot. Коммутируем звук...",
      );
      _activeCallConfSlot = callConfSlot;
      // Слот под номером 0 — это системный микрофон и динамик Mac по умолчанию.
      // Соединяем: звук из АТС (звонка) -> направляем в динамики Mac
      _pjsipGlobal.pjsua_conf_connect(callConfSlot, 0);
      // Соединяем: звук с микрофона Mac -> направляем обратно в АТС (собеседнику)
      if (!_isMuted) {
        _pjsipGlobal.pjsua_conf_connect(0, callConfSlot);
      }
      print("[✅ PJSIP Media] Звуковой мост успешно построен в обе стороны!");
    } else {
      print("[⚠️ PJSIP Media] Звонок активен, но аудио-слот еще не выделен.");
    }

    // Не надо везде "Билли заряжай" делать на камеру, если звонок без нее
    bool hasActiveVideo = false;
    final int mediaCnt = callInfo.ref.media_cnt;
    for (int i = 0; i < mediaCnt; i++) {
      final media = callInfo.ref.media[i];
      if (media.type == pjmedia_type.PJMEDIA_TYPE_VIDEO &&
          media.status == pjsua_call_media_status.PJSUA_CALL_MEDIA_ACTIVE) {
        hasActiveVideo = true;
        break;
      }
    }

    // АКТИВАЦИЯ И ВЫВОД ВИДЕО-ОКНА SDL2
    // Запрашиваем у PJSIP индекс видео-окна, которое закрепилось за этим звонком
    final int videoWinId = _pjsipGlobal.pjsua_call_get_vid_win(callId);

    if (hasActiveVideo && videoWinId != -1) {
      print(
        "[📹 PJSIP Video] Видео согласовано! Окно ID: $videoWinId. Активируем SDL2...",
      );
      // открываем SDL2 окно на экране (1 = TRUE)
      final int winStatus = _pjsipGlobal.pjsua_vid_win_set_show(videoWinId, 1);
      if (winStatus == 0) {
        print("[✅ PJSIP Video] Окно SDL2 выведено!");

        // 🚨 РАЗБЛОКИРУЕМ ОТПРАВКУ ВИДЕО С КАМЕРЫ (Снимаем с паузы)
        // Аргументы: call_id, индекс видеопотока (обычно 0), операция (1 = PJSUA_CALL_VID_STRM_START)
        final int vidStreamStatus = _pjsipGlobal.pjsua_call_set_vid_strm(
          callId,
          pjsua_call_vid_strm_op.PJSUA_CALL_VID_STRM_START_TRANSMIT,
          ffi.nullptr,
        );

        if (vidStreamStatus == 0) {
          print("[🚀 PJSIP Video] Трансляция локальной камеры заряжена!");
        }
        // Состояние для кнопки видео
        if (_lastCallState.state == "Разговор" &&
            _lastCallState.hasVideo != hasActiveVideo) {
          _emitCallState(_lastCallState.copyWith(hasVideo: hasActiveVideo));
        }
      } else {
        print(
          "[❌ PJSIP Video] Не удалось отобразить окно SDL2, код: $winStatus",
        );
      }
    } else {
      // Тушим камеру кыбеням раз без нее
      if (videoWinId != -1) {
        _pjsipGlobal.pjsua_vid_win_set_show(videoWinId, 0);
      }
      _pjsipGlobal.pjsua_call_set_vid_strm(
        callId,
        pjsua_call_vid_strm_op.PJSUA_CALL_VID_STRM_STOP_TRANSMIT,
        ffi.nullptr,
      );
      print(
        "[ℹ️ PJSIP Video] Аудиозвонок (удаленная сторона без видео). Камера погашена.",
      );
    }
  }
  // Освобождаем выделенную память, чтобы избежать утечек
  calloc.free(callInfo);
}

// ГЛОБАЛЬНЫЙ КОЛБЭК ДЛЯ ОТСЛЕЖИВАНИЯ СТАТУСА ЗВОНКА
void dartOnCallState(int callId, ffi.Pointer<pjsip_rx_data> rdata) {
  final callInfo = calloc<pjsua_call_info>();
  final status = _pjsipGlobal.pjsua_call_get_info(callId, callInfo);
  if (status == 0) {
    // Получаем текущее состояние звонка (enum pjsip_inv_state)
    final state = callInfo.ref.state;
    // role: PJSIP_ROLE_UAS (1) — входящий звонок, PJSIP_ROLE_UAC (0) — исходящий
    final isIncomingCall = callInfo.ref.role == pjsip_role_e.PJSIP_ROLE_UAS;
    print("[📞 PJSIP Call] Статус: ${state.value}, входящий: $isIncomingCall");

    if (state == pjsip_inv_state.PJSIP_INV_STATE_INCOMING ||
        (state == pjsip_inv_state.PJSIP_INV_STATE_EARLY && isIncomingCall)) {
      _emitCallState(callInfoOf(callId).copyWith(state: "Входящий вызов..."));
      _activeCallId = callId;
    } else if (state == pjsip_inv_state.PJSIP_INV_STATE_CALLING ||
        state == pjsip_inv_state.PJSIP_INV_STATE_EARLY) {
      _emitCallState(callInfoOf(callId).copyWith(state: "Вызываю..."));
      _activeCallId = callId;
    } else if (state == pjsip_inv_state.PJSIP_INV_STATE_CONNECTING ||
        state == pjsip_inv_state.PJSIP_INV_STATE_CONFIRMED) {
      _emitCallState(callInfoOf(callId).copyWith(state: "Разговор"));
      _activeCallId = callId;
    } else if (state == pjsip_inv_state.PJSIP_INV_STATE_DISCONNECTED) {
      _emitCallState(
        callInfoOf(callId).copyWith(state: "Завершен", isMuted: false),
      );
      _activeCallId = -1; // Сбрасываем ID
      _activeCallConfSlot = -1;
      _isMuted = false;
    }
  } else {
    // Если PJSIP не смог прочитать инфо о звонке, значит ID уже невалиден (звонок уничтожен)
    print(
      "[⚠️ PJSIP Call] Не удалось получить инфо для ID: $callId. Вероятно, вызов завершен АТС.",
    );
    _emitCallState(
      SipCallState(callId: callId, isValid: false, state: "Завершен"),
    );
    _activeCallId = -1;
  }
  calloc.free(callInfo);
}

// Тип второго аргумента вместо ffi.Pointer<pjsip_reg_info> info
// делаем ffi.Pointer<ffi.Void>
void dartOnRegState(int accId, ffi.Pointer<ffi.Void> info) {
  // Проверяем аккаунт
  final accIsValid = _pjsipGlobal.pjsua_acc_is_valid(accId);
  if (accIsValid == 1) {
    print("[🌐 PJSIP] Аккаунт корректный!");
    _regStatusStream.add(0);
  } else {
    print("[❌ PJSIP] Ошибка авторизации или потеря сети.");
    _regStatusStream.add(-1);
    return;
  }
  // Выделяем память под структуру информации об аккаунте
  final accInfo = calloc<pjsua_acc_info>();
  // Если не вызывать _pjsipGlobal.pjsua_acc_get_info, то accInfo.ref.statusAsInt будет 0
  // вызов pjsua_acc_get_info перед чтением полей обязателен — именно он наполняет Dart-структуру
  final status = _pjsipGlobal.pjsua_acc_get_info(accId, accInfo);
  final statusCode = accInfo.ref.statusAsInt;
  final statusCodeStr = accInfo.ref.status_text.ptr$1
      .cast<Utf8>()
      .toDartString();
  print(
    "[🌐 PJSIP Status] Сервер вернул код: status=$status, statusCode=$statusCode, statusCodeStr=$statusCodeStr",
  );
  _regStatusStream.add(statusCode);
  if (statusCode == 200) {
    print(
      "[✅ PJSIP] Успешно зарегистрирован на АТС ($statusCode=$statusCodeStr)!",
    );
  } else if (statusCode >= 400 && statusCode < 500) {
  } else if (statusCode >= 500 && statusCode < 600) {
  } else if (statusCode >= 600) {
  } else {}
}

// ДЛЯ ОБРАБОТКИ ВХОДЯЩЕГО ЗВОНКА
// Она должна быть статической или глобальной, чтобы C-код мог её вызвать
void dartOnIncomingCall(
  int accId,
  int callId,
  ffi.Pointer<pjsip_rx_data> rdata,
) {
  if (_activeCallId != -1 && _activeCallId != callId) {
    // Busy here если уже в звонке
    _pjsipGlobal.pjsua_call_hangup(callId, 486, ffi.nullptr, ffi.nullptr);
    return;
  }
  // Сохраняем ID прилетевшего звонка в глобальную переменную
  _activeCallId = callId;
  String caller = 'Неизвестный номер';
  // Получаем информацию о звонящем
  final callInfo = calloc<pjsua_call_info>();
  if (_pjsipGlobal.pjsua_call_get_info(callId, callInfo) == 0) {
    final remoteStr = callInfo.ref.remote_info;
    if (remoteStr.ptr$1 != ffi.nullptr && remoteStr.slen > 0) {
      final rawUri = remoteStr.ptr$1.cast<Utf8>().toDartString(
        length: remoteStr.slen,
      );
      final match = RegExp(r'sip:(.*?)@').firstMatch(rawUri);
      caller = match?.group(1) ?? rawUri;
    }
  }
  calloc.free(callInfo);

  print("[🔔 PJSIP Callback] Входящий вызов $caller (ID: $_activeCallId)");

  // Отправляем "180 Ringing" на АТС, чтобы у звонящего пошли гудки
  final status = _pjsipGlobal.pjsua_call_answer(
    _activeCallId,
    180,
    ffi.nullptr,
    ffi.nullptr,
  );
  if (status == 0) {
    print("[📢] Отправлен статус 180 Ringing.");
  } else {
    print("[❌] Ошибка отправки 180 Ringing: $status");
  }

  // Отправляем событие во Flutter UI, чтобы вывелась карточка вызова
  _emitCallState(callInfoOf(callId).copyWith(state: "Входящий вызов..."));
}

class SipService {
  int _accId = -1;
  // ФЛАГ ИНИЦИАЛИЗАЦИИ
  static bool _isInitialized = false;

  // Храним ссылки на колбэки здесь, чтобы Garbage Collector их не уничтожил!
  late ffi.NativeCallable _incomingCallCallable;
  late ffi.NativeCallable _regStateCallable;
  late ffi.NativeCallable _callStateCallable;
  late ffi.NativeCallable _callMediaStateCallable;
  late ffi.NativeCallable _callVidStreamCallable;

  // Метод для чистого закрытия PJSIP при выходе из приложения
  void terminate() {
    if (_accId != -1) {
      print("[🔄 PJSIP] Удаляем аккаунт перед выходом...");
      _pjsipGlobal.pjsua_acc_del(_accId);
      _accId = -1;
    }
    print("[🛑 PJSIP] Завершаем работу ядра и освобождаем память...");
    // pjsua_destroy() корректно выгрузит все модули и закроет UDP сокеты
    _pjsipGlobal.pjsua_destroy();
    _isInitialized = false;
    print("[👋 PJSIP] Библиотека успешно остановлена.");
  }

  // МЕТОД ДЛЯ АКТИВНОГО РАЗРЕГИСТРИРОВАНИЯ ПРИ НАЖАТИИ LOGOUT
  void logout() {
    if (_accId != -1) {
      print("[🔄 PJSIP] Удаляем аккаунт из АТС (Логаут)...");
      _pjsipGlobal.pjsua_acc_del(_accId);
      _accId = -1;
    }
  }

  void initAndStart() {
    // ЕСЛИ ЯДРО УЖЕ ЗАПУЩЕНО — НИЧЕГО НЕ ДЕЛАЕМ И ВЫХОДИМ
    if (_isInitialized) {
      print("[ℹ️ PJSIP] Ядро уже работает. Повторная инициализация пропущена.");
      // Сразу шлем статус готовности для нового экрана
      _regStatusStream.add(0);
      return;
    }
    // 1. Загружаем dylib
    final exePath = Platform.resolvedExecutable;
    final contentsDir = File(exePath).parent.parent.path;
    final libPath = '$contentsDir/Frameworks/libpjsua2.dylib';
    final dylib = ffi.DynamicLibrary.open(libPath);
    // 2. Инициализируем наш сгенерированный класс
    _pjsipGlobal = PjsipBindings(dylib);
    // 3. Создаем ядро PJSIP через нативную функцию
    final status = _pjsipGlobal.pjsua_create();
    if (status == 0) {
      // 0 = PJ_SUCCESS
      print("[✅] Ядро PJSIP успешно создано через Dart биндинги!");
    } else {
      print("[❌] Ошибка создания PJSIP: $status");
      return;
    }
    // Выделяем память под конфиги
    final uaCfg = calloc<pjsua_config>();
    final logCfg = calloc<pjsua_logging_config>();
    final mediaCfg = calloc<pjsua_media_config>();
    _pjsipGlobal.pjsua_config_default(uaCfg);
    _pjsipGlobal.pjsua_logging_config_default(logCfg);
    _pjsipGlobal.pjsua_media_config_default(mediaCfg);
    logCfg.ref.level = 5; // 2 умеренный

    // =========================================================================
    // ВСТРАИВАЕМ НАШ КОЛБЭК В КОНФИГУРАЦИЮ PJSIP
    // =========================================================================
    // NativeCallable.listener создает сишный указатель, безопасный для вызова из фоновых потоков
    _incomingCallCallable =
        ffi.NativeCallable<
          ffi.Void Function(ffi.Int32, ffi.Int32, ffi.Pointer<pjsip_rx_data>)
        >.listener(dartOnIncomingCall);

    // ПОДКЛЮЧАЕМ КОЛБЭК СТАТУСА РЕГИСТРАЦИИ ---
    _regStateCallable =
        ffi.NativeCallable<
          ffi.Void Function(ffi.Int32, ffi.Pointer<ffi.Void>)
        >.listener(dartOnRegState);

    // ПОДКЛЮЧАЕМ КОЛБЭК ИЗМЕНЕНИЯ СОСТОЯНИЯ ЗВОНКА
    _callStateCallable =
        ffi.NativeCallable<
          ffi.Void Function(ffi.Int32, ffi.Pointer<pjsip_rx_data>)
        >.listener(dartOnCallState);

    // регистрация медиа-колбэка:
    _callMediaStateCallable =
        ffi.NativeCallable<ffi.Void Function(ffi.Int32)>.listener(
          dartOnCallMediaState,
        );

    // Записываем адрес нашей Dart-функции в структуру конфига PJSIP
    // ДОБАВЛЯЕМ .cast() при присвоении, чтобы Dart не ругался на типы pjsua_acc_id и pjsua_call_id
    // Метод .cast() превратит указатель на функцию в нужный тип в рантайме
    uaCfg.ref.cb.on_incoming_call = _incomingCallCallable.nativeFunction.cast();
    uaCfg.ref.cb.on_call_state = _callStateCallable.nativeFunction.cast();
    uaCfg.ref.cb.on_reg_state2 = _regStateCallable.nativeFunction.cast();
    uaCfg.ref.cb.on_call_media_state = _callMediaStateCallable.nativeFunction
        .cast();

    // Задаем лимиты медиа-портов
    mediaCfg.ref.max_media_ports = 32;
    // если на PCMU согласуется, то двойной ресемплинг 48->8 будет треск давать
    //mediaCfg.ref.clock_rate = 48000;       // Работаем на частоте 48 кГц
    //mediaCfg.ref.snd_clock_rate = 48000;   // Частота звуковой карты
    // Параметры качества звука
    mediaCfg.ref.quality = 10;
    // Максимальное качество ресемплинга (от 1 до 10, по умолчанию 4)
    mediaCfg.ref.ec_tail_len = 200;
    // Длина хвоста эхоподавления (200 мс)
    mediaCfg.ref.no_vad = 1;
    // Отключаем VAD, чтобы не «съедало» начала и концы фраз

    // Инициализируем и запускаем стек
    final int initStatus = _pjsipGlobal.pjsua_init(uaCfg, logCfg, mediaCfg);
    if (initStatus != 0) {
      print("[❌ PJSIP] Ошибка выполнения pjsua_init: $initStatus");
      return;
    }

    final transportCfg = calloc<pjsua_transport_config>();
    _pjsipGlobal.pjsua_transport_config_default(transportCfg);
    transportCfg.ref.port = 5060;

    final transportIdPtr = calloc<ffi.Int32>();
    // Метод .cast() превратит указатель в нужный тип
    _pjsipGlobal.pjsua_transport_create(
      pjsip_transport_type_e.PJSIP_TRANSPORT_UDP,
      transportCfg,
      transportIdPtr.cast(),
    );

    _pjsipGlobal.pjsua_start();
    print("[🚀] PJSIP запущен с поддержкой входящих вызовов!");
    _isInitialized = true;
    _configureAudioCodecs();

    // 📹 ПРОВЕРКА ВИДЕО-УСТРОЙСТВ ПОСЛЕ СТАРТА
    final int vidDevCount = _pjsipGlobal.pjmedia_vid_dev_count();
    print(
      "[📹 PJSIP Video Check] Найдено видео-устройств в системе: $vidDevCount",
    );
    if (vidDevCount == 0) {
      print(
        "[⚠️ PJSIP Video Check] Физические камеры не найдены или у приложения нет NSCameraUsageDescription разрешений.",
      );
    } else {
      print(
        "[✅ PJSIP Video Check] Видео-подсистема успешно инициализирована и готова к работе!",
      );
    }

    // Создаем массив под информацию о кодеках (максимум 10)
    final int maxCodecs = 10;
    final codecInfoArray = calloc<pjsua_codec_info>(maxCodecs);
    final codecCountPtr = calloc<ffi.UnsignedInt>();
    codecCountPtr.value = maxCodecs;

    // Перечисляем видео-кодеки
    final int codecStatus = _pjsipGlobal.pjsua_vid_enum_codecs(
      codecInfoArray,
      codecCountPtr.cast(),
    );
    if (codecStatus == 0) {
      final int count = codecCountPtr.value;
      print("[📹 PJSIP] Найдено зарегистрированных видео-кодеков: $count");

      for (int i = 0; i < count; i++) {
        // Получаем доступ к i-му элементу массива
        final pjsua_codec_info codec = codecInfoArray[i];
        final String codecId = codec.codec_id.ptr$1.cast<Utf8>().toDartString(
          length: codec.codec_id.slen,
        );
        print("    -> Кодек [$i]: $codecId (Приоритет: ${codec.priority})");
      }
    } else {
      print("[❌ PJSIP] Не удалось перечислить видео-кодеки, код: $status");
    }
    calloc.free(codecInfoArray);
    calloc.free(codecCountPtr);
    calloc.free(uaCfg);
    calloc.free(logCfg);
    calloc.free(mediaCfg);
    calloc.free(transportCfg);
    calloc.free(transportIdPtr);
  }

  // Возвращает Pointer<pj_str_t> с заполненными данными
  ffi.Pointer<pj_str_t> _createPjsipString(
    String dartStr,
    List<ffi.Pointer> tracker,
  ) {
    // 1. Выделяем память под саму структуру pj_str_t
    final pjStrPtr = calloc<pj_str_t>();

    // 2. Переводим Dart-строку в массив Си-символов (char*)
    final utf8Ptr = dartStr.toNativeUtf8();
    tracker.add(utf8Ptr); // Сохраняем для последующей очистки

    // 3. Заполняем поля структуры через стандартный ffigen-маппинг
    // В PJSIP структура pj_str_t состоит из ptr (указатель) и slen (длина)
    pjStrPtr.ref.ptr$1 = utf8Ptr.cast<ffi.Char>();
    pjStrPtr.ref.slen = utf8Ptr.length;

    return pjStrPtr;
  }

  void registerAccount(String server, String user, String password) {
    // ЕСЛИ АККАУНТ УЖЕ БЫЛ СОЗДАН РАНЕЕ — УДАЛЯЕМ ЕГО ИЗ PJSIP
    // Если создать аккаунтов больше чем слотов, будет ошибка
    // Assertion failed: (pjsua_var.acc_cnt < (sizeof(pjsua_var.acc)/sizeof(pjsua_var.acc[0]))), function pjsua_acc_add, file pjsua_acc.c, line 548.
    if (_accId != -1) {
      print(
        "[🔄 PJSIP] Удаляем старую конфигурацию аккаунта ID: $_accId перед перезапуском...",
      );
      _pjsipGlobal.pjsua_acc_del(_accId);
      _accId = -1; // Сбрасываем ID
    }

    // Создаем трекер для очистки
    final List<ffi.Pointer> stringsTracker = [];
    try {
      final accCfg = calloc<pjsua_acc_config>();
      _pjsipGlobal.pjsua_acc_config_default(accCfg);

      // Создаем временные строки в памяти C
      final idStr = _createPjsipString("sip:$user@$server", stringsTracker);
      final regStr = _createPjsipString("sip:$server", stringsTracker);
      // "digest" не сработает, нужно "*"
      // это скажет PJSIP использовать этот пароль для любого realm от АТС
      final realmStr = _createPjsipString("*", stringsTracker); // digest
      final userStr = _createPjsipString(user, stringsTracker);
      final passStr = _createPjsipString(password, stringsTracker);
      //final uaStr = _createPjsipString("$user@$server");
      //final uaStrKey = _createPjsipString("User-Agent");

      // ПРИСВАИВАЕМ НАПРЯМУЮ. Dart FFI скопирует содержимое структур в accCfg!
      accCfg.ref.id = idStr.ref;
      accCfg.ref.reg_uri = regStr.ref;
      accCfg.ref.cred_count = 1;
      final cred = accCfg.ref.cred_info[0];

      cred.realm = realmStr.ref;
      cred.username = userStr.ref;
      cred.data$1 =
          passStr.ref; // По-дурацки, смотрим в class pjsip_cred_info биндингов
      cred.data_type = 0; // Plain text password
      // user_id (для некоторых АТС типа Asterisk это критично)
      // TODO: заполнение user_id (для некоторых АТС типа Asterisk это критично)

      //accCfg.ref.vid_in_auto_show = 1;  // Автоматически показывать входящее видео
      //accCfg.ref.vid_out_auto_transmit = 1; // Автоматически начинать передачу своего видео

      final accIdPtr = calloc<ffi.Int32>();
      // Можно добавлять ограниченное кол-во аккаунтов (например, 4)
      // Если закончатся слоты будет
      // Assertion failed: (pjsua_var.acc_cnt < (sizeof(pjsua_var.acc)/sizeof(pjsua_var.acc[0]))), function pjsua_acc_add, file pjsua_acc.c, line 548.
      final status = _pjsipGlobal.pjsua_acc_add(accCfg, 1, accIdPtr.cast());

      if (status == 0) {
        _accId = accIdPtr.value;
        print("[🌐] Аккаунт отправлен на АТС. Локальный ID: $_accId");
      } else {
        print("[❌] Ошибка добавления аккаунта: $status");
      }

      // Освобождаем выделенную память
      calloc.free(accCfg);
      calloc.free(accIdPtr);
    } finally {
      // В САМОМ КОНЦЕ, когда pjsua_acc_add уже отработал,
      // мы удаляем массивы символов, которые насоздавал toNativeUtf8()
      for (final textPtr in stringsTracker) {
        calloc.free(textPtr);
      }
      print("[🧹] Текст строк успешно очищен из памяти. Утечек нет!");
    }
  }

  // Метод совершения исходящего звонка
  void makeCall(String number, String server) {
    if (_accId == -1) {
      print(
        "[❌] Ошибка: Невозможно совершить звонок, аккаунт не зарегистрирован.",
      );
      // Сообщаем UI о завершении, чтобы экран сбросил блокировку звонка
      _emitCallState(
        SipCallState(callId: -1, isValid: false, state: "Завершен"),
      );
      return;
    }
    if (number.isEmpty || server.isEmpty){
      print(
        "[❌] Ошибка: Невозможно совершить звонок, Строка сервера или номера пуста.",
      );
      _emitCallState(
        SipCallState(callId: -1, isValid: false, state: "Завершен"),
      );
      return;
    }
    // Создаем трекер для очистки
    final List<ffi.Pointer> stringsTracker = [];
    try {
      // Формируем целевой SIP URI: sip:102@192.168.1.100
      final targetUri = "sip:$number@$server";
      //final targetUri = "sip:9196@minio02.prod.infra.kvint.io";
      final pjStr = _createPjsipString(targetUri, stringsTracker);
      final callIdPtr = calloc<ffi.Int32>();

      // Создаем структуру настроек вызова
      final callSetting = calloc<pjsua_call_setting>();
      _pjsipGlobal.pjsua_call_setting_default(callSetting);
      // Явно указываем, что в звонке должен быть только 1 поток
      // Из-за m=text 4002 RTP/AVP 100 98
      // для ДСИ валится звонок с ошибкой 486 Busy here
      callSetting.ref.aud_cnt = 1;
      callSetting.ref.vid_cnt = 0; // По умолчанию, стартуем без видео, re-INVITE в помощь

      // Поле txt_cnt отвечает за Real-Time Text. Выставляем в 0.
      callSetting.ref.txt_cnt = 0;
      // Отключаем включение заблокированных/неактивных медиа-линий
      // По умолчанию там PJSUA_CALL_INCLUDE_DISABLED_MEDIA, меняем флаг на 0
      callSetting.ref.flag = 0;
      print("[📞 PJSIP] Инициируем вызов на: $targetUri ...");
      _emitCallState(
        SipCallState(
          callId: -1,
          isValid: true,
          state: "Вызываю...",
          stateCode: 1,
          lastStatusCode: 180,
          remoteNumber: number,
        ),
      ); // Сразу выставляем статус старта

      // Передаем заполненную структуру msgData четвертым аргументом (вместо ffi.nullptr)
      final status = _pjsipGlobal.pjsua_call_make_call(
        _accId,
        pjStr,
        callSetting, // настройки вызова по умолчанию
        ffi.nullptr, // Передаем нашу структуру с кастомным User-Agent
        ffi.nullptr,
        callIdPtr.cast(),
      );

      if (status == 0) {
        print(
          "[✅ PJSIP] Звонок успешно запущен! Идентификатор звонка ID: ${callIdPtr.value}",
        );
      } else {
        print("[❌ PJSIP] Ошибка инициализации звонка. Код: $status");
        // PJSIP не смог начать звонок — сообщаем UI о завершении,
        // чтобы экраны сбросили блокировку
        _emitCallState(
          SipCallState(callId: -1, isValid: false, state: "Завершен"),
        );
      }

      // Чистим память
      calloc.free(pjStr);
      calloc.free(callIdPtr);
      calloc.free(callSetting);
    } finally {
      // В САМОМ КОНЦЕ, когда pjsua_acc_add уже отработал,
      // мы удаляем массивы символов, которые насоздавал toNativeUtf8()
      for (final textPtr in stringsTracker) {
        calloc.free(textPtr);
      }
      print("[🧹] Текст строк успешно очищен из памяти. Утечек нет!");
    }
  }

  // Получение данных по аккаунту
  Map<String, String> get account {
    if (_accId == -1) return {};
    final Map<String, String> result = {};
    final accInfo = calloc<pjsua_acc_info>();
    final status = _pjsipGlobal.pjsua_acc_get_info(_accId, accInfo);
    if (status == 0) {
      // Извлекаем reg_uri, который мы туда записывали: "sip:192.168.1.100"
      final pjStr = accInfo.ref.acc_uri;
      if (pjStr.ptr$1 != ffi.nullptr && pjStr.slen > 0) {
        final fullUri = pjStr.ptr$1.cast<Utf8>().toDartString(
          length: pjStr.slen,
        );
        result['uri'] = fullUri;
        // Номер (между "sip:" и "@")
        final numMatch = RegExp(r'sip:(.*?)@').firstMatch(fullUri);
        result['number'] = numMatch?.group(1) ?? 'Unknown';
        result['server'] = fullUri.split("@").last;
        result['status_code'] = accInfo.ref.statusAsInt.toString();
        result['status_text'] = accInfo.ref.status_text.ptr$1
            .cast<Utf8>()
            .toDartString();
      }
    }
    calloc.free(accInfo);
    return result;
  }

  // МЕТОД ДЛЯ СБРОСА/ОТМЕНЫ АКТИВНОГО ЗВONKA
  void hangup() {
    if (_activeCallId == -1) {
      print("[ℹ️] Нет активного звонка для сброса.");
      return;
    }
    print("[📴 PJSIP] Сбрасываем звонок ID: $_activeCallId ...");
    if (_pjsipGlobal.pjsua_call_is_active(_activeCallId) == 1) {
      // Функция pjsua_call_hangup принимает ID звонка, код ответа (обычно 0 для сброса)
      // и опциональные текстовые заголовки.
      final status = _pjsipGlobal.pjsua_call_hangup(
        _activeCallId,
        0,
        ffi.nullptr,
        ffi.nullptr,
      );
      if (status == 0) {
        print("[✅ PJSIP] Запрос на сброс отправлен.");
      } else {
        print("[❌ PJSIP] Ошибка сброса звонка: $status");
      }
    }
    _activeCallId = -1;
    _activeCallConfSlot = -1;
    _isMuted = false;
    _emitCallState(SipCallState(callId: -1, isValid: false, state: "Завершен"));
  }

  // ВЫКЛ/ВКЛ МИКРОФОНА ВО ВРЕМЯ РАЗГОВОРА
  // Отключаем направление микрофон -> звонок (0 = системный вход).
  // Собеседник перестает слышать нас, но мы продолжаем слышать его.
  void toggleMute() {
    if (_activeCallId == -1) return;
    final callInfo = calloc<pjsua_call_info>();
    if (_pjsipGlobal.pjsua_call_get_info(_activeCallId, callInfo) != 0) {
      calloc.free(callInfo);
      return;
    }
    final callConfSlot = callInfo.ref.conf_slot;
    calloc.free(callInfo);
    if (callConfSlot == -1) return;

    final status = _isMuted
        ? _pjsipGlobal.pjsua_conf_connect(0, callConfSlot)
        : _pjsipGlobal.pjsua_conf_disconnect(0, callConfSlot);
    if (status != 0) {
      print("[❌ PJSIP Mute] Ошибка переключения микрофона, код: $status");
      return;
    }
    _isMuted = !_isMuted;
    print("[🎤 PJSIP Mute] Микрофон ${_isMuted ? 'выключен' : 'включен'}");
    _emitCallState(
      callInfoOf(_activeCallId).copyWith(isMuted: _isMuted),
    );
  }

  // ДОБАВЛЯЕМ МЕТОД ДЛЯ ПРИНЯТИЯ ВХОДЯЩЕГО ЗВОНКА
  void answer({bool withVideo = true}) {
    if (_activeCallId == -1) {
      print("[ℹ️ PJSIP] Нет активного вызова для ответа.");
      return;
    }
    print("[📞 PJSIP] Поднимаем трубку для звонка ID: $_activeCallId ...");
    final callSettings = calloc<pjsua_call_setting>();
    _pjsipGlobal.pjsua_call_setting_default(callSettings);
    callSettings.ref.aud_cnt = 1;
    callSettings.ref.vid_cnt = withVideo ? 1 : 0;
    callSettings.ref.txt_cnt = 0;
    callSettings.ref.flag = 0;

    // Отправляем SIP-код "200 OK" (поднятие трубки) на АТС
    // Третий и четвертый аргументы — настройки вызова и кастомные заголовки (нам не нужны)
    final status = _pjsipGlobal.pjsua_call_answer2(
      _activeCallId,
      callSettings,
      200,
      ffi.nullptr,
      ffi.nullptr,
    );
    calloc.free(callSettings);

    if (status == 0) {
      print("[✅ PJSIP] Звонок принят (200 OK)");
      _emitCallState(
        callInfoOf(_activeCallId).copyWith(state: "Разговор", hasVideo: withVideo),
      );
    } else {
      print("[❌ PJSIP] Ошибка поднятия трубки. Код: $status");
    }
  }

  // ПЕРЕКЛЮЧЕНИЕ ВИДЕО ВО ВРЕМЯ РАЗГОВОРА (SIP re-INVITE)
  void toggleVideo(bool enable) {
    if (_activeCallId == -1) return;
    final op = enable
        ? pjsua_call_vid_strm_op.PJSUA_CALL_VID_STRM_ADD
        : pjsua_call_vid_strm_op.PJSUA_CALL_VID_STRM_REMOVE;
    print("[📹 PJSIP] Запрос на ${enable ? 'включение' : 'выключение'} видео...");

    final status = _pjsipGlobal.pjsua_call_set_vid_strm(
      _activeCallId,
      op,
      ffi.nullptr,
    );

    if (status == 0) {
      // Включаем видос, если собеседник отклонит видео,
      // dartOnCallMediaState сам вернет флаг в false.
      _emitCallState(callInfoOf(_activeCallId).copyWith(hasVideo: enable));
    } else {
      print("[❌ PJSIP] Не удалось изменить видеопоток, код: $status");
    }
  }

  void _configureAudioCodecs() {
    /* Поднимаем повыше кодеки чем PCMU 8000 Гц
          для более высокого качества связи, ибо без этого
          будет такая картина, а хотелось бы через OPUS/G722
      uuid_dump 857c7ee2-4c66-402b-84d3-0a9be88bad5b
      ...
      Channel-Read-Codec-Name: PCMU
      Channel-Read-Codec-Rate: 8000
      Channel-Write-Codec-Name: PCMU
      Channel-Write-Codec-Rate: 8000
      variable_rtp_use_codec_string: OPUS,G722,PCMU,PCMA,H264,VP8
         */
    final maxCodecs = 32;
    final codecInfoArray = calloc<pjsua_codec_info>(maxCodecs);
    final codecCountPtr = calloc<ffi.UnsignedInt>();
    codecCountPtr.value = maxCodecs;

    if (_pjsipGlobal.pjsua_enum_codecs(codecInfoArray, codecCountPtr.cast()) == 0) {
      final count = codecCountPtr.value;
      print("[🎵 PJSIP] Доступные аудио-кодеки ($count):");

      for (int i = 0; i < count; i++) {
        final codec = codecInfoArray[i];
        final String codecId = codec.codec_id.ptr$1.cast<Utf8>().toDartString(
          length: codec.codec_id.slen,
        );
        print("     -> $codecId (приоритет: ${codec.priority})");

        final List<ffi.Pointer> tracker = [];
        final codecIdPjStr = _createPjsipString(codecId, tracker);

        // Выставляем высший приоритет для HD-кодеков
        if (codecId.toLowerCase().contains('opus')) {
          _pjsipGlobal.pjsua_codec_set_priority(codecIdPjStr, 255);
        } else if (codecId.toLowerCase().contains('g722')) {
          _pjsipGlobal.pjsua_codec_set_priority(codecIdPjStr, 250);
        } else if (codecId.toLowerCase().contains('pcmu') ||
            codecId.toLowerCase().contains('pcma')) {
          // Оставляем как запасной вариант
          _pjsipGlobal.pjsua_codec_set_priority(codecIdPjStr, 130);
        } else {
          // Отключаем старые мыльные кодеки (speex, gsm, ilbc)
          _pjsipGlobal.pjsua_codec_set_priority(codecIdPjStr, 0);
        }

        calloc.free(codecIdPjStr);
        for (final ptr in tracker) {
          calloc.free(ptr);
        }
      }
    }

    calloc.free(codecInfoArray);
    calloc.free(codecCountPtr);
  }
}
