import 'package:flutter/material.dart';

import '../models/group_state.dart';
import '../services/websocket_service.dart';

/// Раздел «Участники»: все участники группы.
/// Долгое нажатие открывает действия — назначить админом или
/// поменять личные разрешения.
class GroupMembersSection extends StatefulWidget {
  final WebSocketService wsService;
  final GroupState state;
  final String myUsername;
  final VoidCallback onChanged;

  const GroupMembersSection({
    super.key,
    required this.wsService,
    required this.state,
    required this.myUsername,
    required this.onChanged,
  });

  @override
  State<GroupMembersSection> createState() => _GroupMembersSectionState();
}

class _GroupMembersSectionState extends State<GroupMembersSection> {
  void _showActions(GroupMemberState member) {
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
                    : (isAdmined ? 'Админ' : 'Участник'),
              ),
            ),
            const Divider(height: 1),
            if (canManage && member.role != 'owner') ...[
              if (!isAdmined)
                ListTile(
                  leading: const Icon(Icons.shield),
                  title: const Text('Ты теперь админ'),
                  onTap: () {
                    Navigator.pop(ctx);
                    widget.wsService.sendCommand(
                      '/group_promote ${state.group} @${member.username}',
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
                      '/group_demote ${state.group} @${member.username}',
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

  void _showPermissions(GroupMemberState member) {
    final state = widget.state;
    // Если личных прав нет, показываем права роли — их и материализуем
    // при первом переключении, чтобы не потерять остальное.
    final current = member.personal
        ? Set<String>.from(member.permissions)
        : Set<String>.from(state.roleUserPermissions);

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
              // Сначала материализуем полный набор, потом правки —
              // иначе переключатель потеряет остальные права.
              for (final perm in kGroupPermissions) {
                final want = next.contains(perm);
                final had = member.personal
                    ? member.permissions.contains(perm)
                    : state.roleUserPermissions.contains(perm);
                if (want != had) {
                  await widget.wsService.sendCommand(
                    '/group_permission ${state.group} @${member.username} '
                    '$perm ${want ? "on" : "off"}',
                  );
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
                  children: kGroupPermissions.map((p) {
                    final title = kGroupPermissionTitles[p] ?? p;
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
        title: const Text('Участники'),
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
                  state.membersVisible
                      ? 'В группе нет участников'
                      : 'Список участников скрыт настройками группы',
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
                        : (m.role == 'admin' ? 'Админ' : 'Участник'),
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
