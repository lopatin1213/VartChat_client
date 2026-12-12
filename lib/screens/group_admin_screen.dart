import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/group_state.dart';
import '../services/protocol.dart';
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
  late String _group;
  GroupState? _state;
  StreamSubscription<Uint8List>? _sub;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _group = widget.group.replaceFirst(RegExp(r'^[#&]'), '');
    _sub = widget.wsService.onMessage.listen(_onPacket);
    _requestState();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _onPacket(Uint8List data) {
    try {
      final parsed = Protocol.parsePacket(data);
      debugPrint(
        '[ADMIN] пакет type=0x${parsed.type.toRadixString(16).toUpperCase()} '
        'len=${data.length} ожидаем 0x0D',
      );
      if (parsed.type != Protocol.MSG_TYPE_GROUP_STATE) return;
      final incoming = GroupState.parse(parsed.payload);
      debugPrint(
        '[ADMIN] состояние группы "${incoming.group}" '
        'участников=${incoming.members.length} '
        'my_role=${incoming.myRole} can_manage=${incoming.canManage} '
        'групп=${incoming.groups.length}',
      );
      if (incoming.group.toLowerCase() != _group.toLowerCase()) {
        debugPrint(
          '[ADMIN] пропускаю: пакет про "${incoming.group}", '
          'открыта "$_group"',
        );
        return;
      }
      if (!mounted) return;
      setState(() {
        _state = incoming;
        _loading = false;
        _error = null;
      });
    } catch (e, st) {
      debugPrint('[ADMIN] ошибка разбора пакета 0x0D: $e\n$st');
    }
  }

  void _requestState() {
    debugPrint('[ADMIN] запрашиваю состояние группы "$_group"');
    setState(() {
      _loading = true;
      _error = null;
    });
    widget.wsService.sendCommand('/group_state $_group');
  }

  void _switchGroup(String group) {
    if (group.toLowerCase() == _group.toLowerCase()) return;
    setState(() {
      _group = group;
      _state = null;
    });
    _requestState();
  }

  /// Переключает право участника. Если у него персональных прав нет,
  /// сначала материализуем набор из роли, чтобы не потерять остальное.
  Future<void> _toggle(GroupMemberState member, String permission,
      bool enable) async {
    final current = member.personal
        ? Set<String>.from(member.permissions)
        : Set<String>.from(
            member.role == 'owner'
                ? kGroupPermissions
                : (_state?.roleUserPermissions ?? const {'write_message'}),
          );

    if (enable) {
      current.add(permission);
    } else {
      current.remove(permission);
    }

    // Проводим изменения, не теряя уже включённые права.
    final toChange = <String>[];
    for (final p in kGroupPermissions) {
      final want = current.contains(p);
      if (member.personal) {
        if (want && !member.has(p)) toChange.add('$p:on');
        if (!want && member.has(p)) toChange.add('$p:off');
      }
    }
    if (!member.personal) {
      for (final p in kGroupPermissions) {
        if (current.contains(p)) toChange.add('$p:on');
      }
    } else if (toChange.isEmpty) {
      toChange.add('$permission:${enable ? 'on' : 'off'}');
    }

    for (final item in toChange) {
      final parts = item.split(':');
      await widget.wsService.sendCommand(
        '/group_permission $_group @${member.username} ${parts[0]} ${parts[1]}',
      );
    }
    if (!mounted) return;
    // Ответ придёт пакетом состояния; на всякий случай обновим.
    _requestState();
  }

  Future<void> _setRole(GroupMemberState member, String role) async {
    final cmd = role == 'admin'
        ? '/group_promote $_group @${member.username}'
        : '/group_demote $_group @${member.username}';
    await widget.wsService.sendCommand(cmd);
    if (!mounted) return;
    _requestState();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Права группы ${_state?.groupName ?? _group}'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh),
            onPressed: _requestState,
          ),
          if ((_state?.groups ?? const []).length > 1)
            PopupMenuButton<String>(
              tooltip: 'Сменить группу',
              icon: const Icon(Icons.swap_horiz),
              onSelected: _switchGroup,
              itemBuilder: (context) {
                final groups = _state?.groups ?? const <GroupSummary>[];
                return groups
                    .map(
                      (g) => CheckedPopupMenuItem<String>(
                        value: g.group,
                        checked:
                            g.group.toLowerCase() == _group.toLowerCase(),
                        child: Text(g.title),
                      ),
                    )
                    .toList();
              },
            ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, textAlign: TextAlign.center),
              const SizedBox(height: 12),
              FilledButton(onPressed: _requestState, child: const Text('Повторить')),
            ],
          ),
        ),
      );
    }
    final state = _state;
    if (state == null) {
      return const Center(child: Text('Нет данных о группе'));
    }
    if (state.members.isEmpty) {
      return const Center(child: Text('В группе нет участников'));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildLegend(state),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            itemCount: state.members.length,
            itemBuilder: (context, i) => _buildMemberRow(state, state.members[i]),
          ),
        ),
      ],
    );
  }

  Widget _buildLegend(GroupState state) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Row(
        children: [
          const Expanded(flex: 3, child: Text('Участник')),
          Expanded(
            flex: 2,
            child: Text(
              'Роль',
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
          Expanded(
            flex: 4,
            child: Row(
              children: kGroupPermissions
                  .map(
                    (p) => Expanded(
                      child: Tooltip(
                        message: p,
                        child: Text(
                          kGroupPermissionTitles[p] ?? p,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.labelSmall,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMemberRow(GroupState state, GroupMemberState member) {
    final canEdit = state.canManage && !member.isOwner;
    final adminOnly = state.myRole != 'owner' && state.myRole != 'admin';

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '@${member.username}',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                if (member.personal)
                  Text(
                    'персонально',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: member.isOwner
                ? const Chip(
                    label: Text('владелец'),
                    visualDensity: VisualDensity.compact,
                  )
                : DropdownButton<String>(
                    value: member.isAdmin ? 'admin' : 'member',
                    isDense: true,
                    underline: const SizedBox.shrink(),
                    onChanged: canEdit
                        ? (v) {
                            if (v != null) _setRole(member, v);
                          }
                        : null,
                    items: const [
                      DropdownMenuItem(value: 'member', child: Text('участник')),
                      DropdownMenuItem(value: 'admin', child: Text('админ')),
                    ],
                  ),
          ),
          Expanded(
            flex: 4,
            child: Wrap(
              spacing: 4,
              runSpacing: 2,
              children: kGroupPermissions.map((p) {
                final allowedByRole = member.has(p);
                final isAdminOnly = kAdminOnlyPermissions.contains(p);
                final needAdmin = isAdminOnly && !member.isAdmin;
                final enabled =
                    canEdit && !needAdmin && !adminOnly && !member.isOwner;

                return SizedBox(
                  width: 62,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        kGroupPermissionTitles[p] ?? p,
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                      Switch(
                        value: allowedByRole,
                        materialTapTargetSize:
                            MaterialTapTargetSize.shrinkWrap,
                        onChanged: enabled
                            ? (v) => _toggle(member, p, v)
                            : null,
                      ),
                    ],
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }
}
