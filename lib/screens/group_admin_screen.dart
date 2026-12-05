import 'package:flutter/material.dart';
import '../services/websocket_service.dart';

class GroupAdminScreen extends StatefulWidget {
  final WebSocketService wsService;
  final String group;
  final String myUsername;

  const GroupAdminScreen({
    super.key,
    required this.wsService,
    required this.group,
    required this.myUsername,
  });

  @override
  State<GroupAdminScreen> createState() => _GroupAdminScreenState();
}

class _GroupAdminScreenState extends State<GroupAdminScreen> {
  final _subjectController = TextEditingController();
  final _permissionController = TextEditingController(text: 'pin');

  static const _permissions = <String, String>{
    'pin': 'Закреплять сообщения',
    'write_message': 'Писать сообщения',
    'profile': 'Менять профиль группы',
    'delete': 'Удалять сообщения',
    'promote': 'Управлять админами',
  };

  @override
  void dispose() {
    _subjectController.dispose();
    _permissionController.dispose();
    super.dispose();
  }

  String get _groupTag =>
      widget.group.startsWith('#') ? widget.group : '#${widget.group}';

  Future<void> _run(String command, String successText) async {
    await widget.wsService.sendCommand(command);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(successText)),
    );
  }

  String _subject() {
    final raw = _subjectController.text.trim();
    if (raw.isEmpty) return '';
    if (raw == 'user') return 'user';
    return raw.startsWith('@') ? raw : '@$raw';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Администрирование $_groupTag'),
        actions: [
          IconButton(
            tooltip: 'Список ролей',
            icon: const Icon(Icons.list_alt),
            onPressed: () => _run(
              '/group_roles $_groupTag',
              'Запрошен список ролей',
            ),
          ),
          IconButton(
            tooltip: 'Список прав',
            icon: const Icon(Icons.policy),
            onPressed: () => _run(
              '/group_perms $_groupTag',
              'Запрошен список прав',
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _subjectController,
            decoration: const InputDecoration(
              labelText: 'Кому (@username или user для всех)',
              hintText: '@vasya',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _permissionController.text,
            decoration: const InputDecoration(
              labelText: 'Право',
              border: OutlineInputBorder(),
            ),
            items: _permissions.entries
                .map(
                  (e) => DropdownMenuItem(
                    value: e.key,
                    child: Text('${e.value} (${e.key})'),
                  ),
                )
                .toList(),
            onChanged: (v) {
              if (v != null) _permissionController.text = v;
            },
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.check),
                  label: const Text('Включить'),
                  onPressed: () {
                    final subject = _subject();
                    if (subject.isEmpty) return;
                    _run(
                      '/group_permission $_groupTag $subject '
                      '${_permissionController.text} on',
                      'Выдано: ${_permissionController.text} для $subject',
                    );
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.close),
                  label: const Text('Выключить'),
                  onPressed: () {
                    final subject = _subject();
                    if (subject.isEmpty) return;
                    _run(
                      '/group_permission $_groupTag $subject '
                      '${_permissionController.text} off',
                      'Отозвано: ${_permissionController.text} у $subject',
                    );
                  },
                ),
              ),
            ],
          ),
          const Divider(height: 40),
          ListTile(
            leading: const Icon(Icons.arrow_upward),
            title: const Text('Назначить админом'),
            subtitle: const Text('Использует @username из поля выше'),
            onTap: () {
              final subject = _subject();
              if (subject.isEmpty || subject == 'user') return;
              _run(
                '/group_promote $_groupTag $subject',
                'Запрос: $subject → админ',
              );
            },
          ),
          ListTile(
            leading: const Icon(Icons.arrow_downward),
            title: const Text('Снять админа'),
            subtitle: const Text('Возврат к роли member'),
            onTap: () {
              final subject = _subject();
              if (subject.isEmpty || subject == 'user') return;
              _run(
                '/group_demote $_groupTag $subject',
                'Запрос: $subject → участник',
              );
            },
          ),
          const Divider(height: 40),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Как это работает',
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Персональное право перекрывает ролевое. '
                    'Права delete и promote не выдаются роли user — '
                    'только конкретному человеку. Ответ сервера '
                    'приходит в чат как системное сообщение.',
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
