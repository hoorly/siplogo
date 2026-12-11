import 'dart:async';

import 'package:flutter/material.dart';
import 'package:siplogo/screens/call_screen.dart';
import 'package:siplogo/screens/dialpad_screen.dart';
import 'package:siplogo/sip_service.dart';
import 'package:siplogo/utils/contacts_manager.dart';
import 'package:siplogo/utils/phone_number_manager.dart';

class ContactsScreen extends StatefulWidget {
  final SipService sipService;

  const ContactsScreen({super.key, required this.sipService});

  @override
  State<ContactsScreen> createState() => _ContactsScreenState();
}

class _ContactsScreenState extends State<ContactsScreen> {
  final ContactsManager _contactsManager = ContactsManager();
  List<Contact> _contacts = [];
  bool _isLoading = true;
  StreamSubscription<SipCallState>? _callStatusSubscription;

  @override
  void initState() {
    super.initState();
    _loadContacts();
    // Входящий вызов на экране контактов открывает общий экран звонка
    if (isCallActive && currentCallState.state == "Входящий вызов...") {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showCallScreen(context, widget.sipService);
      });
    }
    _callStatusSubscription = sipCallStateStream.listen((s) {
      if (!mounted) return;
      if (isCallActive && s.state == "Входящий вызов...") {
        showCallScreen(context, widget.sipService);
      }
    });
  }

  @override
  void dispose() {
    _callStatusSubscription?.cancel();
    super.dispose();
  }

  Future<void> _loadContacts() async {
    final loaded = await _contactsManager.load();
    if (mounted) {
      setState(() {
        _contacts = loaded;
        _isLoading = false;
      });
    }
  }

  Future<void> _saveContacts() async {
    await _contactsManager.save(_contacts);
  }

  void _showAddContactDialog() {
    final nameController = TextEditingController();
    final numberController = TextEditingController();
    showDialog(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('Новый контакт'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameController,
                decoration: const InputDecoration(
                  labelText: 'Имя контакта',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.person),
                ),
                textInputAction: TextInputAction.next,
                autofocus: true,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: numberController,
                decoration: const InputDecoration(
                  labelText: 'Номер',
                  border: OutlineInputBorder(),
                  prefixIcon: Icon(Icons.dialpad),
                ),
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: false,
                  signed: false,
                ),
                onSubmitted: (_) => _submitNewContact(
                  dialogContext,
                  nameController,
                  numberController,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Отмена'),
            ),
            ElevatedButton(
              onPressed: () => _submitNewContact(
                dialogContext,
                nameController,
                numberController,
              ),
              child: const Text('Добавить'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _submitNewContact(
    BuildContext dialogContext,
    TextEditingController nameController,
    TextEditingController numberController,
  ) async {
    final contact = _contactsManager.buildContact(
      nameController.text,
      numberController.text,
      _contacts,
    );
    if (contact == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Не удалось добавить контакт: проверьте имя, номер и отсутствие дубликатов',
            ),
          ),
        );
      }
      return;
    }
    setState(() => _contacts.add(contact));
    await _saveContacts();
    if (dialogContext.mounted) {
      Navigator.of(dialogContext).pop();
    }
  }

  Future<void> _deleteContact(Contact contact) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить контакт?'),
        content: Text('${contact.name} (${contact.number}) будет удалён.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _contacts.removeWhere((c) => c.number == contact.number));
    await _saveContacts();
  }

  void _handleCall(Contact contact) {
    // Звонок уже идёт — блокируем новый, сообщаем пользователю
    if (isCallActive || isCallScreenOpen) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Звонок уже идёт')),
      );
      return;
    }
    final account = widget.sipService.account;
    if (account['server'] == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Аккаунт SIP не зарегистрирован')),
      );
      return;
    }
    widget.sipService.makeCall(contact.number, account['server']!);
    // Общий экран звонка, переиспользуемый с диалпада; имя контакта
    // известно сразу — передаём его, чтобы не искать в книге контактов
    showCallScreen(context, widget.sipService, peerName: contact.name);
  }

  void _goToDialpad() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => DialpadScreen(sipService: widget.sipService),
      ),
    );
  }

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(
            Icons.people_outline,
            size: 72,
            color: Colors.grey.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 16),
          Text(
            'Контактов пока нет',
            style: TextStyle(fontSize: 18, color: Colors.grey.shade600),
          ),
          const SizedBox(height: 8),
          const Text(
            'Нажмите + чтобы добавить контакт',
            style: TextStyle(fontSize: 14, color: Colors.grey),
          ),
        ],
      ),
    );
  }

  Widget _buildContactTile(Contact contact) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: Colors.indigo.shade100,
          child: Text(
            contact.name.isEmpty
                ? '?'
                : contact.name.characters.first.toUpperCase(),
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: Colors.indigo.shade700,
            ),
          ),
        ),
        title: Text(
          contact.name,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(formatDisplayNumber(contact.number)),
        trailing: IconButton(
          icon: const Icon(Icons.delete_outline, color: Colors.red),
          onPressed: () => _deleteContact(contact),
        ),
        onTap: () => _handleCall(contact),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Контакты'),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.dialpad),
            tooltip: 'Номеронабиратель',
            onPressed: _goToDialpad,
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : (_contacts.isEmpty
                ? _buildEmptyState()
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    itemCount: _contacts.length,
                    itemBuilder: (context, index) =>
                        _buildContactTile(_contacts[index]),
                  )),
      floatingActionButton: FloatingActionButton(
        onPressed: _showAddContactDialog,
        child: const Icon(Icons.add),
      ),
    );
  }
}
