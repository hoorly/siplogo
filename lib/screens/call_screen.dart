import 'dart:async';

import 'package:flutter/material.dart';
import 'package:siplogo/sip_service.dart';
import 'package:siplogo/utils/phone_number_manager.dart';
import 'package:siplogo/utils/ringtone_player.dart';

// Глобальный флаг, чтобы экран звонка открывался только один раз
// независимо от того, с какого экрана (диалпад или контакты) позвонили
bool _isCallScreenOpen = false;
bool get isCallScreenOpen => _isCallScreenOpen;

// Открыть экран звонка, если он ещё не открыт (в т.ч. из слушателей
// входящих вызовов на других экранах).
// Флаг выставляем СИНХРОННО до push, иначе два события стрима в одном
// кадре (например из диалпада и контактов) могут открыть экран дважды
void showCallScreen(BuildContext context, SipService sipService) {
  if (_isCallScreenOpen || !context.mounted) {
    return;
  }
  _isCallScreenOpen = true;
  Navigator.of(context).push(
    MaterialPageRoute(builder: (context) => CallScreen(sipService: sipService)),
  );
}

// Функциональность экрана активного звонка.
// Раньше это был showModalBottomSheet в диалпаде — вынесен в отдельный
// экран, чтобы переиспользоваться и при звонке из списка контактов,
// и при входящем вызове.
class CallScreen extends StatefulWidget {
  final SipService sipService;

  const CallScreen({super.key, required this.sipService});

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
  final RingtonePlayer _ringtone = RingtonePlayer();

  @override
  void initState() {
    super.initState();
    if (currentCallState.state == "Входящий вызов...") {
      _ringtone.start();
    }
    // СЛУШАЕМ СТАТУС ЗВОНКА и управляем таймером и автозакрытием
    _callStatusSubscription = sipCallStateStream.listen((s) {
      if (!mounted) return;
      switch (s.state) {
        case "Вызываю..." || "Входящий вызов...":
          _isFinishing = false;
          _stopCallTimer();
          _secondsNotifier.value = 0;
        case "Разговор":
          _isFinishing = false;
          _secondsNotifier.value = 0;
          _ringtone.stop();
          _startCallTimer();
        case "Завершен":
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
      _secondsNotifier.value += 1;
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

  String _displayTitle(SipCallState callState) {
    if (callState.remoteNumber.isNotEmpty) {
      return formatDisplayNumber(callState.remoteNumber);
    }
    if (callState.remoteName.isNotEmpty) {
      return callState.remoteName;
    }
    return callState.isIncoming ? "Входящий вызов" : "Разговор";
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.indigo.shade900,
      body: StreamBuilder<SipCallState>(
        stream: sipCallStateStream,
        initialData: currentCallState,
        builder: (context, snapshot) {
          final callState = snapshot.data;
          final stateText = callState?.state ?? "Завершен";
          final bool isIncoming =
              stateText == "Входящий вызов..." ||
              (callState?.isIncoming ?? false);

          return SafeArea(
            child: Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    callState == null ? "" : _displayTitle(callState),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (stateText == "Разговор")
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
                      if (stateText == "Разговор") ...[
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
                          if (Navigator.canPop(context)) {
                            Navigator.of(context).pop();
                          }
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
