import 'package:flutter/material.dart';

import '../models/group_state.dart';
import '../services/websocket_service.dart';

/// Раздел «Разрешения»: базовые права обычного участника.
/// Отдельных базовых прав у администрации нет — она получает те же
/// права, а всё сверх них выдаётся конкретному админу.
class GroupPermissionsSection extends StatefulWidget {
  final WebSocketService wsService;
  final GroupState state;
  final VoidCallback onChanged;

  const GroupPermissionsSection({
    super.key,
    required this.wsService,
    required this.state,
    required this.onChanged,
  });

  @override
  State<GroupPermissionsSection> createState() =>
      _GroupPermissionsSectionState();
}

class _GroupPermissionsSectionState extends State<GroupPermissionsSection> {
  late Set<String> _user;

  @override
  void initState() {
    super.initState();
    _user = Set<String>.from(widget.state.roleUserPermissions);
  }

  @override
  void didUpdateWidget(GroupPermissionsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state.roleUserPermissions !=
        widget.state.roleUserPermissions) {
      _user = Set<String>.from(widget.state.roleUserPermissions);
    }
  }

  Future<void> _set(String permission, bool enabled) async {
    setState(() {
      if (enabled) {
        _user.add(permission);
      } else {
        _user.remove(permission);
      }
    });
    await widget.wsService.sendCommand(
      '/group_permission ${widget.state.group} user $permission '
      '${enabled ? "on" : "off"}',
    );
    widget.onChanged();
  }

  @override
  Widget build(BuildContext context) {
    final canManage = widget.state.canManage;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Разрешения'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh),
            onPressed: widget.onChanged,
          ),
        ],
      ),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Text(
              'Базовые права участника. Они одинаковые у всех, включая '
              'администрацию: дополнительно права выдают конкретному '
              'человеку в разделе «Участники» или на экране прав админа.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const Divider(),
          ...kGroupPermissions.map((p) {
            final title = kGroupPermissionTitles[p] ?? p;
            // Удалять сообщения может только администрация.
            final blocked = p == 'delete';
            final lockedWrite = p == 'write_message';
            return SwitchListTile(
              title: Text(title),
              subtitle: blocked
                  ? const Text('Только администрация')
                  : (lockedWrite
                      ? const Text('Есть у участника всегда')
                      : null),
              value: _user.contains(p),
              onChanged: canManage && !blocked && !lockedWrite
                  ? (v) => _set(p, v)
                  : null,
            );
          }),
          const Divider(),
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Создатель группы имеет все права всегда, '
              'независимо от этих настроек.',
              style: TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
