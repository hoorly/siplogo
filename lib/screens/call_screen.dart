import 'dart:async';

import 'package:flutter/material.dart';
import 'package:siplogo/sip_service.dart';
import 'package:siplogo/utils/contacts_manager.dart';
import 'package:siplogo/utils/phone_number_manager.dart';
import 'package:siplogo/utils/ringtone_player.dart';

// Глобальный флаг, чтобы экран звонка открывался только один раз
// независимо от того, с какого экрана (диалпад или контакты) позвонили
bool _isCallScreenOpen = false;
bool get isCallScreenOpen => _isCallScreenOpen;

// Открыть экран звонка, если он ещё не открыт (в т.ч. из слушателей
// входящих вызовов на других экранах).
// Флаг выставляем СИНХРОННО до push, иначе два события стрима в одном
// кадре (например из диалпада и контактов) могут открыть экран дважды.
// [peerName] — известное имя собеседника (передаётся из списка контактов).
void showCallScreen(
  BuildContext context,
  SipService sipService, {
  String? peerName,
}) {
  if (_isCallScreenOpen || !context.mounted) {
    return;
  }
  // Не переоткрывать экран звонка, если активного вызова нет (_activeCallId == -1)
  if (!isCallActive) {
    return;
  }
  _isCallScreenOpen = true;
  Navigator.of(context).push(
    MaterialPageRoute(
      builder: (context) =>
          CallScreen(sipService: sipService, peerName: peerName),
    ),
  );
}

// Функциональность экрана активного звонка.
// Раньше это был showModalBottomSheet в диалпаде — вынесен в отдельный
// экран, чтобы переиспользоваться и при звонке из списка контактов,
// и при входящем вызове.
class CallScreen extends StatefulWidget {
  final SipService sipService;
  // Имя собеседника, если оно уже известно (звонок из списка контактов)
  final String? peerName;

  const CallScreen({super.key, required this.sipService, this.peerName});

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  StreamSubscription<SipCallState>? _callStatusSubscription;
  // Таймер для отсчета времени разговора
  Timer? _callTimer;
  final ValueNotifier<int> _secondsNotifier = ValueNotifier<int>(0);
  // Флаг, что звонок завершился и экран закроется через секунду
  bool _isFinishing = false;
  // Edge-детектор перехода в established: сбрасываем таймер только один раз,
  // иначе каждое событие стрима (mute, video) обнуляло бы отсчёт
  bool _wasEstablished = false;
  // Момент начала разговора (wall clock) + стартовая длительность из PJSIP,
  // чтобы таймер показывал реальное время разговора, а не 00:00 при
  // открытии экрана посреди звонка
  DateTime? _connectedAt;
  Duration _connectBase = Duration.zero;
  // Отслеживаем established ли сейчас звонок, чтобы показать таймер
  bool _isEstablishedNow = false;
  final RingtonePlayer _ringtone = RingtonePlayer();
  // Заголовок верхней панели: имя собеседника (резолвится асинхронно
  // только для входящих звонков через книгу контактов)
  String _peerTitle = '';

  @override
  void initState() {
    super.initState();
    _peerTitle = _fallbackTitle(currentCallState);
    _resolvePeerTitle(currentCallState);
    _isEstablishedNow = currentCallState.isEstablished;
    _wasEstablished = currentCallState.isEstablished;
    if (_isEstablishedNow) {
      _connectBase = currentCallState.connectDuration;
      _connectedAt = DateTime.now();
      _secondsNotifier.value = _connectBase.inSeconds;
      _startCallTimer();
    }
    if (currentCallState.state == "Входящий вызов...") {
      _ringtone.start();
    }
    // СЛУШАЕМ СТАТУС ЗВОНКА и управляем таймером и автозакрытием
    _callStatusSubscription = sipCallStateStream.listen((s) {
      if (!mounted) return;
      _resolvePeerTitle(s);
      // Переход в established определяем по числовому stateCode (isEstablished),
      // а не по строковой метке — метки можно менять, логика не сломается
      if (s.isEstablished && !_wasEstablished) {
        _isFinishing = false;
        _ringtone.stop();
        _connectBase = s.connectDuration;
        _connectedAt = DateTime.now();
        _secondsNotifier.value = _connectBase.inSeconds;
        _startCallTimer();
      }
      _wasEstablished = s.isEstablished;
      if (s.isEstablished != _isEstablishedNow) {
        _isEstablishedNow = s.isEstablished;
        if (mounted) setState(() {});
      }
      if (s.isDisconnected) {
        _stopCallTimer();
        _secondsNotifier.value = 0;
        _ringtone.stop();
        _scheduleAutoClose();
      }
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _isCallScreenOpen = false;
    _stopCallTimer();
    _ringtone.stop();
    _callStatusSubscription?.cancel();
    _secondsNotifier.dispose();
    super.dispose();
  }

  // Запускаем таймер разговора; колбэк проверяет live-флаг _disposed,
  // т.к. тик может прилететь ПОСЛЕ dispose() в уже уничтоженный State.
  // Раньше это приводило к "ValueNotifier used after disposed".
  bool _disposed = false;

  void _startCallTimer() {
    _callTimer?.cancel();
    _callTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || !mounted) return;
      final startedAt = _connectedAt;
      if (startedAt == null) return;
      final elapsed = DateTime.now().difference(startedAt);
      _secondsNotifier.value = _connectBase.inSeconds + elapsed.inSeconds;
    });
  }

  void _stopCallTimer() {
    _callTimer?.cancel();
    _callTimer = null;
  }

  // Если звонок завершился на стороне АТС/собеседника — автоматически
  // закрываем экран, чтобы пользователь успел прочитать результат
  void _scheduleAutoClose() {
    if (_isFinishing) return;
    _isFinishing = true;
    Future.delayed(const Duration(seconds: 1), () {
      if (mounted && Navigator.canPop(context)) {
        Navigator.of(context).pop();
      }
    });
  }

  // Вспомогательная функция для отрисовки строки таймера
  String _formatDuration(int seconds) {
    final mm = (seconds ~/ 60).toString().padLeft(2, "0");
    final ss = (seconds % 60).toString().padLeft(2, "0");
    return "$mm:$ss";
  }

  // Запасной заголовок без учёта телефонной книги
  String _fallbackTitle(SipCallState callState) {
    if (callState.remoteNumber.isNotEmpty) {
      return formatDisplayNumber(callState.remoteNumber);
    }
    if (callState.remoteDisplayName.isNotEmpty) {
      return callState.remoteDisplayName;
    }
    if (callState.remoteName.isNotEmpty) {
      return callState.remoteName;
    }
    return callState.isIncoming ? "Входящий вызов" : "Разговор";
  }

  // Резолвим имя собеседника: если имя уже известно (звонок из списка
  // контактов) — используем его синхронно; иначе ищем в книге контактов
  // (актуально для входящих вызовов), затем SIP-заголовок, затем номер
  void _resolvePeerTitle(SipCallState callState) {
    final known = widget.peerName?.trim() ?? '';
    if (known.isNotEmpty) {
      if (_peerTitle != known) setState(() => _peerTitle = known);
      return;
    }
    final fallback = _fallbackTitle(callState);
    final number = callState.remoteNumber.trim();
    if (number.isEmpty) {
      if (_peerTitle != fallback) setState(() => _peerTitle = fallback);
      return;
    }
    ContactsManager.nameForNumber(number).then((name) {
      if (!mounted) return;
      final title = name.isNotEmpty ? name : fallback;
      if (_peerTitle != title) setState(() => _peerTitle = title);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.indigo.shade900,
      appBar: AppBar(
        title: Text(
          _peerTitle,
          textAlign: TextAlign.center,
          overflow: TextOverflow.ellipsis,
        ),
        centerTitle: true,
        backgroundColor: Colors.indigo.shade800,
        foregroundColor: Colors.white,
      ),
      body: StreamBuilder<SipCallState>(
        stream: sipCallStateStream,
        initialData: currentCallState,
        builder: (context, snapshot) {
          final callState = snapshot.data;
          final stateText = callState?.state ?? "Завершен";
          final bool isIncoming =
              stateText == "Входящий вызов..." ||
              (callState?.isIncoming ?? false);
          // Показываем таймер только в established-состоянии звонка
          final bool established = callState?.isEstablished ?? false;

          return SafeArea(
            child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (established)
                    ValueListenableBuilder<int>(
                      valueListenable: _secondsNotifier,
                      builder: (context, sec, _) => Text(
                        _formatDuration(sec),
                        style: TextStyle(
                          fontSize: 18,
                          color: Colors.indigo.shade100,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    )
                  else
                    Text(
                      stateText,
                      style: TextStyle(
                        fontSize: 18,
                        color: Colors.white,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  const SizedBox(height: 40),
                  // РЯД С КНОПКАМИ УПРАВЛЕНИЯ ЗВОНКОМ
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // КНОПКА ВКЛ/ВЫКЛ ВИДЕО (только в разговоре)
                      if (established) ...[
                        IconButton(
                          icon: Icon(
                            (callState?.hasVideo ?? false)
                                ? Icons.videocam
                                : Icons.videocam_off,
                            size: 32,
                          ),
                          color: Colors.white,
                          style: IconButton.styleFrom(
                            backgroundColor:
                                (callState?.hasVideo ?? false)
                                ? Colors.blueAccent
                                : Colors.white24,
                            padding: const EdgeInsets.all(20),
                          ),
                          onPressed: () {
                            final currentVid = callState?.hasVideo ?? false;
                            widget.sipService.toggleVideo(!currentVid);
                          },
                        ),
                        const SizedBox(width: 32),
                      ],
                      // КНОПКА СБРОСА (Отображается ВСЕГДА)
                      IconButton(
                        icon: const Icon(Icons.call_end, size: 36),
                        color: Colors.white,
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.red,
                          padding: const EdgeInsets.all(20),
                        ),
                        onPressed: () {
                          widget.sipService.hangup();
                        },
                      ),
                      // КНОПКА МИКРОФОНА (справа от сброса, всегда видна)
                      const SizedBox(width: 32),
                      IconButton(
                        icon: Icon(
                          (callState?.isMuted ?? false)
                              ? Icons.mic_off
                              : Icons.mic,
                          size: 32,
                        ),
                        color: Colors.white,
                        style: IconButton.styleFrom(
                          backgroundColor:
                              (callState?.isMuted ?? false)
                              ? Colors.red
                              : Colors.white24,
                          padding: const EdgeInsets.all(20),
                        ),
                        onPressed: () {
                          widget.sipService.toggleMute();
                        },
                      ),
                      // КНОПКА ОТВЕТА (Появляется ТОЛЬКО при входящем звонке)
                      if (isIncoming && stateText == "Входящий вызов...") ...[
                        const SizedBox(width: 40),
                        IconButton(
                          icon: const Icon(Icons.call, size: 36),
                          color: Colors.white,
                          style: IconButton.styleFrom(
                            backgroundColor: Colors.green,
                            padding: const EdgeInsets.all(20),
                          ),
                          onPressed: () {
                            // Поднять трубку (видео по умолчанию погашено)
                            widget.sipService.answer(withVideo: false);
                            // Экран НЕ закрываем, так как статус сменится
                          },
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
