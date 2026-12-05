import 'package:flutter/material.dart';
import '../services/websocket_service.dart';

class GroupProfileScreen extends StatefulWidget {
  final WebSocketService wsService;
  final String group;
  final String myUsername;

  const GroupProfileScreen({
    super.key,
    required this.wsService,
    required this.group,
    required this.myUsername,
  });

  @override
  State<GroupProfileScreen> createState() => _GroupProfileScreenState();
}

class _GroupProfileScreenState extends State<GroupProfileScreen> {
  final _descriptionController = TextEditingController();

  String get _groupTag =>
      widget.group.startsWith('#') ? widget.group : '#${widget.group}';

  @override
  void dispose() {
    _descriptionController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final text = _descriptionController.text.trim();
    if (text.isEmpty) return;
    await widget.wsService.sendCommand('/group_profile $_groupTag $text');
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Запрос на изменение описания отправлен')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Профиль $_groupTag'),
        actions: [
          IconButton(
            tooltip: 'Запросить профиль',
            icon: const Icon(Icons.refresh),
            onPressed: () => widget.wsService.sendCommand(
              '/group_profile $_groupTag',
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _descriptionController,
            maxLines: 4,
            decoration: const InputDecoration(
              labelText: 'Описание группы',
              hintText: 'О чём эта группа',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          FilledButton.icon(
            icon: const Icon(Icons.save),
            label: const Text('Сохранить описание'),
            onPressed: _save,
          ),
          const SizedBox(height: 24),
          const Text(
            'Текущее описание, название и создатель приходят '
            'ответом в чат по кнопке выше. Изменять описание '
            'может владелец или участник с правом profile.',
          ),
        ],
      ),
    );
  }
}
