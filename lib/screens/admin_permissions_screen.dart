import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/group_state.dart';
import '../services/protocol.dart';
import '../services/websocket_service.dart';

/// Права одного админа: переключатели прав сверх обычного участника.
class AdminPermissionsScreen extends StatefulWidget {
  final WebSocketService wsService;
  final String group;
  final String member;
  final String baseRole;

  const AdminPermissionsScreen({
    super.key,
    required this.wsService,
    required this.group,
    required this.member,
    this.baseRole = 'admin',
  });

  @override
  State<AdminPermissionsScreen> createState() => _AdminPermissionsScreenState();
}

class _AdminPermissionsScreenState extends State<AdminPermissionsScreen> {
  StreamSubscription<Uint8List>? _sub;
  GroupState? _state;
  bool _waiting = true;

  GroupMemberState? get _member {
    final list = _state?.members ?? const <GroupMemberState>[];
    for (final m in list) {
      if (m.username.toLowerCase() == widget.member.toLowerCase()) return m;
    }
    return null;
  }

  /// Права, которые сейчас действуют у админа: база у него такая же,
  /// как у обычного участника, сверх неё — только персональные.
  Set<String> get _current {
    final m = _member;
    final base = Set<String>.from(
      _state?.roleUserPermissions ?? const <String>{'write_message'},
    );
    if (m == null) return base;
    return m.personal ? Set<String>.from(m.permissions) : base;
  }

  @override
  void initState() {
    super.initState();
    _sub = widget.wsService.onMessage.listen(_onPacket);
    _refresh();
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  void _onPacket(Uint8List data) {
    try {
      final parsed = Protocol.parsePacket(data);
      if (parsed.type != Protocol.MSG_TYPE_GROUP_STATE) return;
      final incoming = GroupState.parse(parsed.payload);
      if (!mounted) return;
      setState(() {
        _state = incoming;
        _waiting = false;
      });
    } catch (_) {
      // Чужие пакеты не относятся к этому экрану.
    }
  }

  void _refresh() {
    widget.wsService.sendCommand('/group_state ${widget.group}');
  }

  Future<void> _toggle(String permission, bool enable) async {
    final before = _current;
    final after = Set<String>.from(before);
    if (enable) {
      after.add(permission);
    } else {
      after.remove(permission);
    }

    setState(() => _waiting = true);
    // Материализуем полный набор: правки шлём по каждому отличию,
    // иначе первая же правка потеряет остальные права.
    for (final p in kGroupPermissions) {
      final want = after.contains(p);
      final had = before.contains(p);
      if (want != had) {
        await widget.wsService.sendCommand(
          '/group_permission ${widget.group} @${widget.member} '
          '$p ${want ? "on" : "off"}',
        );
      }
    }
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final current = _current;
    return Scaffold(
      appBar: AppBar(
        title: Text('Права @${widget.member}'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
        ],
      ),
      body: ListView(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Text(
              'Права администратора. Право писать в группу есть всегда, '
              'а права обычного участника настраиваются отдельно.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const Divider(),
          ...kGroupPermissions.map((p) {
            final title = kGroupPermissionTitles[p] ?? p;
            final lockedWrite = p == 'write_message';
            return SwitchListTile(
              title: Text(title),
              subtitle: lockedWrite
                  ? const Text('Есть у админа всегда')
                  : null,
              value: current.contains(p),
              onChanged: lockedWrite ? null : (v) => _toggle(p, v),
            );
          }),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.person_remove),
            title: const Text('Снять админа'),
            onTap: () async {
              await widget.wsService.sendCommand(
                '/group_demote ${widget.group} @${widget.member}',
              );
              if (mounted) Navigator.pop(context);
            },
          ),
        ],
      ),
    );
  }
}
