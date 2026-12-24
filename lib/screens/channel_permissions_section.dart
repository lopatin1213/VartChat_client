import 'package:flutter/material.dart';

import '../models/channel_state.dart';
import '../services/websocket_service.dart';

/// Раздел «Разрешения» канала: базовые права обычного подписчика.
/// По умолчанию подписчик ничего делать не может (канал только для чтения).
class ChannelPermissionsSection extends StatefulWidget {
  final WebSocketService wsService;
  final ChannelState state;
  final VoidCallback onChanged;

  const ChannelPermissionsSection({
    super.key,
    required this.wsService,
    required this.state,
    required this.onChanged,
  });

  @override
  State<ChannelPermissionsSection> createState() =>
      _ChannelPermissionsSectionState();
}

class _ChannelPermissionsSectionState extends State<ChannelPermissionsSection> {
  late Set<String> _user;

  @override
  void initState() {
    super.initState();
    _user = Set<String>.from(widget.state.roleUserPermissions);
  }

  @override
  void didUpdateWidget(ChannelPermissionsSection oldWidget) {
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
      '/channel_permission ${widget.state.channel} user $permission '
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
              'Базовые права подписчика канала. По умолчанию подписчик '
              'может только читать: дополнительно права можно выдать '
              'конкретному человеку в разделе «Подписчики».',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const Divider(),
          ...kChannelPermissions.map((p) {
            final title = kChannelPermissionTitles[p] ?? p;
            // Удалять сообщения и назначать админов может только администрация.
            final blocked = kChannelAdminOnlyPermissions.contains(p);
            return SwitchListTile(
              title: Text(title),
              subtitle: blocked ? const Text('Только администрация') : null,
              value: _user.contains(p),
              onChanged: canManage && !blocked ? (v) => _set(p, v) : null,
            );
          }),
          const Divider(),
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text(
              'Создатель канала имеет все права всегда, '
              'независимо от этих настроек. Админ канала может писать '
              'всегда.',
              style: TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }
}
