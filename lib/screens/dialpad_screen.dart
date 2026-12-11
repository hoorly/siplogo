import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:siplogo/screens/call_screen.dart';
import 'package:siplogo/screens/register_screen.dart';
import 'package:siplogo/sip_service.dart';
import 'package:siplogo/utils/phone_number_manager.dart';

class DialpadScreen extends StatefulWidget {
  final SipService sipService;

  const DialpadScreen({super.key, required this.sipService});

  @override
  State<DialpadScreen> createState() => _DialpadScreenState();
}

class _DialpadScreenState extends State<DialpadScreen> {
  String _inputNumber = "";
  late Map<String, String> account;
  StreamSubscription<SipCallState>? _callStatusSubscription;
  // ДОБАВЛЯЕМ FOCUS NODE ДЛЯ КЛАВИАТУРЫ
  final FocusNode _focusNode = FocusNode();
  // ДОБАВЛЯЕМ ФЛАГ БЛОКИРОВКИ ПОВТОРНЫХ ЗВОНКОВ
  bool _isCallingInProgress = false;

  @override
  void initState() {
    super.initState();
    account = widget.sipService.account;
    // Если экран диалпада открыт, пока звонок ещё идёт,
    // сразу показываем общий экран звонка
    if (isCallActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showCallScreen(context, widget.sipService);
      });
    }
    // СЛУШАЕМ СТАТУС ЗВОНКА: входящие вызовы открывают экран звонка,
    // а статус "Завершен" снимает блокировку повторного звонка
    _callStatusSubscription = sipCallStateStream.listen((s) {
      if (!mounted) return;
      if (isCallActive &&
          (s.state == "Вызываю..." || s.state == "Входящий вызов...")) {
        showCallScreen(context, widget.sipService);
      } else if (s.state == "Завершен") {
        setState(() => _isCallingInProgress = false);
      }
    });
    // Запрашиваем фокус сразу после отрисовки первого кадра
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _callStatusSubscription?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  void _handleKeyEvent(KeyEvent event) {
    // Реагируем только на нажатие клавиши (KeyDownEvent),
    // чтобы не дублировать ввод при отпускании (KeyUpEvent)
    if (event is KeyDownEvent) {
    } else {
      return;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      // Если нажат Backspace (удаление)
      _backspace();
    } else if (event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter) {
      // Если нажат Enter / Return (совершить звонок)
      _handleCall();
    } else if (event.character != null) {
      _pressKey(event.character!);
    }
  }

  void _pressKey(String value) {
    setState(() {
      _inputNumber += value;
    });
  }

  void _backspace() {
    if (_inputNumber.isNotEmpty) {
      setState(() {
        _inputNumber = _inputNumber.substring(0, _inputNumber.length - 1);
      });
    }
  }

  void _handleCall() {
    if (_isCallingInProgress || _inputNumber.isEmpty) {
      return;
    }
    if (isCallActive || isCallScreenOpen) {
      // Звонок уже идёт — блокируем новый, сообщаем пользователю
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Звонок уже идёт')),
      );
      return;
    }
    setState(() {
      _isCallingInProgress = true;
    });
    // Экран звонка откроется автоматически по первому событию статус-стрима
    widget.sipService.makeCall(_inputNumber, account['server']!);
  }

  // Вспомогательный виджет для отрисовки круглых кнопок диалпада
  Widget _buildDialButton(String text) {
    return Container(
      margin: const EdgeInsets.all(8),
      child: InkWell(
        onTap: () => _pressKey(text),
        borderRadius: BorderRadius.circular(40),
        child: Container(
          width: 70,
          height: 70,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.grey.withValues(alpha: 0.15),
          ),
          alignment: Alignment.center,
          child: Text(
            text,
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w500),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    /* На экране диалпада можно набирать с клавиатуры,
       нажатие на экран GestureDetector возвращает фокус ввода,
       слушаем клавиатуру, поэтому KeyboardListener
    */
    return GestureDetector(
      onTap: () {
        if (!_focusNode.hasFocus) {
          _focusNode.requestFocus();
        }
      },
      child: KeyboardListener(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: _handleKeyEvent, // Наш обработчик нажатий
        child: Scaffold(
          appBar: AppBar(
            title: Text('Линия: ${account['number']}'),
            actions: [
              IconButton(
                icon: const Icon(Icons.logout, color: Colors.red),
                onPressed: () {
                  // Сначала безопасно удаляем SIP-аккаунт из памяти PJSIP
                  widget.sipService.logout();
                  // Возврат на экран авторизации
                  Navigator.pushReplacement(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const RegisterScreen(),
                    ),
                  );
                },
              ),
            ],
          ),
          body: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(
                vertical: 24.0,
                horizontal: 16.0,
              ),
              child: Container(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    // Дисплей набранного номера
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Text(
                            _inputNumber.isEmpty
                                ? "Введите номер"
                                : formatDisplayNumber(_inputNumber),
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 31,
                              fontWeight: FontWeight.bold,
                              color: _inputNumber.isEmpty
                                  ? Colors.grey
                                  : Colors.black,
                            ),
                          ),
                        ),
                        if (_inputNumber.isNotEmpty)
                          IconButton(
                            icon: const Icon(
                              Icons.backspace_outlined,
                              size: 28,
                            ),
                            onPressed: _backspace,
                          ),
                      ],
                    ),
                    const SizedBox(height: 40),

                    //Сетка кнопок 3х4
                    Column(
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _buildDialButton("1"),
                            _buildDialButton("2"),
                            _buildDialButton("3"),
                          ],
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _buildDialButton("4"),
                            _buildDialButton("5"),
                            _buildDialButton("6"),
                          ],
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _buildDialButton("7"),
                            _buildDialButton("8"),
                            _buildDialButton("9"),
                          ],
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _buildDialButton("*"),
                            _buildDialButton("0"),
                            _buildDialButton("#"),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),

                    // Кнопка вызова
                    IconButton(
                      icon: const Icon(Icons.call, size: 40),
                      color: Colors.green,
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.green.withValues(alpha: 0.2),
                        padding: const EdgeInsets.all(20),
                      ),
                      onPressed: _handleCall,
                    ),
                    const SizedBox(height: 20),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}