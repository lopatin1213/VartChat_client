import 'package:flutter/material.dart';

import '../models/channel_state.dart';
import '../services/websocket_service.dart';
import 'channel_admin_permissions_screen.dart';

/// Раздел «Администрация» канала: создатель и текущие админы.
/// Тап по админу открывает отдельный экран с переключателями прав.
class ChannelAdminSection extends StatelessWidget {
  final WebSocketService wsService;
  final ChannelState state;
  final VoidCallback onChanged;

  const ChannelAdminSection({
    super.key,
    required this.wsService,
    required this.state,
    required this.onChanged,
  });

  void _openAdmin(BuildContext context, ChannelMemberState m) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChannelAdminPermissionsScreen(
          wsService: wsService,
          channel: state.channel,
          member: m.username,
        ),
      ),
    ).then((_) => onChanged());
  }

  @override
  Widget build(BuildContext context) {
    final staff = state.staff;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Администрация'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh),
            onPressed: onChanged,
          ),
        ],
      ),
      body: staff.isEmpty
          ? const Center(child: Text('Создатель и админы не найдены'))
          : ListView.separated(
              itemCount: staff.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final m = staff[i];
                final isCreator = m.isOwner ||
                    m.username.toLowerCase() == state.creator.toLowerCase();
                return ListTile(
                  leading: CircleAvatar(
                    child: Text(m.username.isEmpty
                        ? '?'
                        : m.username[0].toUpperCase()),
                  ),
                  title: Text('@${m.username}'),
                  subtitle: Text(isCreator ? 'Создатель' : 'Админ'),
                  trailing: isCreator || !state.canManage
                      ? (isCreator
                          ? const Icon(Icons.workspace_premium)
                          : null)
                      : const Icon(Icons.chevron_right),
                  onTap: isCreator || !state.canManage
                      ? null
                      : () => _openAdmin(context, m),
                );
              },
            ),
    );
  }
}
