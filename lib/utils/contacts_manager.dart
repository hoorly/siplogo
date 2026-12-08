import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Модель контакта телефонной книги.
class Contact {
  final String name;
  final String number;

  const Contact({required this.name, required this.number});

  Map<String, String> toJson() => {'name': name, 'number': number};

  factory Contact.fromJson(Map<String, dynamic> json) => Contact(
    name: json['name'] as String? ?? '',
    number: json['number'] as String? ?? '',
  );
}

/// Управляет списком контактов и сохраняет его в памяти устройства.
class ContactsManager {
  static const String _storageKey = 'sip_contacts';
  static const String _emptyList = '[]';

  /// Загружает список контактов из памяти устройства.
  /// Возвращает пустой список, если данные отсутствуют или повреждены.
  Future<List<Contact>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw == null || raw.isEmpty || raw == _emptyList) {
        return [];
      }
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map<String, dynamic>>()
          .map(Contact.fromJson)
          .toList();
    } catch (e) {
      print("[❌ ContactsManager] Ошибка загрузки контактов: $e");
      return [];
    }
  }

  /// Сохраняет список контактов в память устройства.
  Future<void> save(List<Contact> contacts) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(contacts.map((c) => c.toJson()).toList());
      await prefs.setString(_storageKey, encoded);
      print(
        "[💾 ContactsManager] Список контактов сохранён (${contacts.length}).",
      );
    } catch (e) {
      print("[❌ ContactsManager] Ошибка сохранения контактов: $e");
    }
  }

  /// Валидирует и нормализует добавляемый контакт.
  /// Возвращает [Contact] либо `null`, если данные некорректны или дублируются.
  Contact? buildContact(String name, String number, List<Contact> existing) {
    final trimmedName = name.trim();
    final trimmedNumber = number.trim();
    if (trimmedName.isEmpty || trimmedNumber.isEmpty) {
      return null;
    }
    // Разрешаем только цифры и сервисные символы набора
    if (!RegExp(r'^[0-9*#]+$').hasMatch(trimmedNumber)) {
      return null;
    }
    // Защита от дублирования номеров.
    final isDuplicate = existing.any((c) => c.number == trimmedNumber);
    if (isDuplicate) {
      return null;
    }
    return Contact(name: trimmedName, number: trimmedNumber);
  }
}
