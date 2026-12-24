import 'package:flutter/material.dart';

import '../models/channel_state.dart';
import '../services/websocket_service.dart';

/// Раздел «Подписчики» канала: список подписчиков с ролями.
/// Тап открывает действия — назначить админом, снять админа,
/// поменять личные разрешения.
class ChannelMembersSection extends StatefulWidget {
  final WebSocketService wsService;
  final ChannelState state;
  final VoidCallback onChanged;

  const ChannelMembersSection({
    super.key,
    required this.wsService,
    required this.state,
    required this.onChanged,
  });

  @override
  State<ChannelMembersSection> createState() => _ChannelMembersSectionState();
}

class _ChannelMembersSectionState extends State<ChannelMembersSection> {
  Set<String> _baseFor(ChannelMemberState member) {
    final state = widget.state;
    if (member.personal) return Set<String>.from(member.permissions);
    if (member.role == 'admin') {
      return Set<String>.from(state.roleAdminPermissions);
    }
    return Set<String>.from(state.roleUserPermissions);
  }

  void _showActions(ChannelMemberState member) {
    final state = widget.state;
    final canManage = state.canManage;
    final isAdmined = member.role == 'admin';
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: CircleAvatar(
                child: Text(member.username.isEmpty
                    ? '?'
                    : member.username[0].toUpperCase()),
              ),
              title: Text('@${member.username}'),
              subtitle: Text(
                member.role == 'owner'
                    ? 'Создатель'
                    : (isAdmined ? 'Админ' : 'Подписчик'),
              ),
            ),
            const Divider(height: 1),
            if (canManage && member.role != 'owner') ...[
              if (!isAdmined)
                ListTile(
                  leading: const Icon(Icons.shield),
                  title: const Text('Назначить админом'),
                  onTap: () {
                    Navigator.pop(ctx);
                    widget.wsService.sendCommand(
                      '/channel_promote ${state.channel} @${member.username}',
                    );
                    widget.onChanged();
                  },
                )
              else
                ListTile(
                  leading: const Icon(Icons.person_remove),
                  title: const Text('Снять админа'),
                  onTap: () {
                    Navigator.pop(ctx);
                    widget.wsService.sendCommand(
                      '/channel_demote ${state.channel} @${member.username}',
                    );
                    widget.onChanged();
                  },
                ),
              ListTile(
                leading: const Icon(Icons.tune),
                title: const Text('Разрешения'),
                onTap: () {
                  Navigator.pop(ctx);
                  _showPermissions(member);
                },
              ),
            ] else if (member.role != 'owner')
              const ListTile(
                leading: Icon(Icons.lock_outline),
                title: Text('Только администрация может менять права'),
              ),
            if (member.role == 'owner')
              const ListTile(
                leading: Icon(Icons.workspace_premium),
                title: Text('У создателя все права всегда'),
              ),
          ],
        ),
      ),
    );
  }

  void _showPermissions(ChannelMemberState member) {
    final state = widget.state;
    final current = _baseFor(member);

    showDialog<void>(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setInner) {
            Future<void> toggle(String p, bool v) async {
              final next = Set<String>.from(current);
              if (v) {
                next.add(p);
              } else {
                next.remove(p);
              }
              setInner(() {
                current
                  ..clear()
                  ..addAll(next);
              });
              // Если персональных прав нет, материализуем полный набор:
              // при первой же правке сервер создаёт запись с нуля.
              if (!member.personal) {
                for (final perm in kChannelPermissions) {
                  if (next.contains(perm)) {
                    await widget.wsService.sendCommand(
                      '/channel_permission ${state.channel} @${member.username} '
                      '$perm on',
                    );
                  }
                }
              } else {
                for (final perm in kChannelPermissions) {
                  final want = next.contains(perm);
                  final had = member.permissions.contains(perm);
                  if (want != had) {
                    await widget.wsService.sendCommand(
                      '/channel_permission ${state.channel} @${member.username} '
                      '$perm ${want ? "on" : "off"}',
                    );
                  }
                }
              }
              widget.onChanged();
            }

            return AlertDialog(
              title: Text('Права @${member.username}'),
              content: SizedBox(
                width: 320,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: kChannelPermissions.map((p) {
                    final title = kChannelPermissionTitles[p] ?? p;
                    return SwitchListTile(
                      dense: true,
                      title: Text(title),
                      value: current.contains(p),
                      onChanged: (v) => toggle(p, v),
                    );
                  }).toList(),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Готово'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final members = state.members;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Подписчики'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh),
            onPressed: widget.onChanged,
          ),
        ],
      ),
      body: members.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  state.canManage
                      ? 'Подписчиков пока нет'
                      : 'Список подписчиков может смотреть только администрация канала',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView.separated(
              itemCount: members.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final m = members[i];
                return ListTile(
                  leading: CircleAvatar(
                    child: Text(
                      m.username.isEmpty ? '?' : m.username[0].toUpperCase(),
                    ),
                  ),
                  title: Text('@${m.username}'),
                  subtitle: Text(
                    m.role == 'owner'
                        ? 'Создатель'
                        : (m.role == 'admin' ? 'Админ' : 'Подписчик'),
                  ),
                  trailing: m.personal
                      ? const Icon(Icons.star_border, size: 18)
                      : null,
                  onLongPress: () => _showActions(m),
                  onTap: () => _showActions(m),
                );
              },
            ),
    );
  }
}
