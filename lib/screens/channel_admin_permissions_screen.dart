import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/channel_state.dart';
import '../services/protocol.dart';
import '../services/websocket_service.dart';

/// Права одного админа канала: переключатели прав сверх обычного подписчика.
class ChannelAdminPermissionsScreen extends StatefulWidget {
  final WebSocketService wsService;
  final String channel;
  final String member;

  const ChannelAdminPermissionsScreen({
    super.key,
    required this.wsService,
    required this.channel,
    required this.member,
  });

  @override
  State<ChannelAdminPermissionsScreen> createState() =>
      _ChannelAdminPermissionsScreenState();
}

class _ChannelAdminPermissionsScreenState
    extends State<ChannelAdminPermissionsScreen> {
  StreamSubscription<Uint8List>? _sub;
  ChannelState? _state;
  bool _waiting = true;

  ChannelMemberState? get _member {
    final list = _state?.members ?? const <ChannelMemberState>[];
    for (final m in list) {
      if (m.username.toLowerCase() == widget.member.toLowerCase()) return m;
    }
    return null;
  }

  /// Права, которые сейчас действуют у админа: база админа канала,
  /// сверх неё — только персональные.
  Set<String> get _current {
    final m = _member;
    final base = Set<String>.from(
      _state?.roleAdminPermissions ?? const <String>{'write_message'},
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
      if (parsed.type != Protocol.MSG_TYPE_CHANNEL_STATE) return;
      final incoming = ChannelState.parse(parsed.payload);
      if (incoming.channel.toLowerCase() != widget.channel.toLowerCase()) {
        return;
      }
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
    widget.wsService.sendCommand('/channel_state ${widget.channel}');
  }

  Future<void> _toggle(String permission, bool enable) async {
    final member = _member;
    final before = _current;
    final after = Set<String>.from(before);
    if (enable) {
      after.add(permission);
    } else {
      after.remove(permission);
    }

    setState(() => _waiting = true);
    if (member == null || !member.personal) {
      // Персональной записи ещё нет — материализуем весь набор.
      for (final p in kChannelPermissions) {
        if (after.contains(p)) {
          await widget.wsService.sendCommand(
            '/channel_permission ${widget.channel} @${widget.member} '
            '$p on',
          );
        }
      }
    } else {
      for (final p in kChannelPermissions) {
        final want = after.contains(p);
        final had = before.contains(p);
        if (want != had) {
          await widget.wsService.sendCommand(
            '/channel_permission ${widget.channel} @${widget.member} '
            '$p ${want ? "on" : "off"}',
          );
        }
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
              'Права администратора канала. Право писать есть у админа '
              'всегда, а права обычного подписчика настраиваются отдельно.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          const Divider(),
          ...kChannelPermissions.map((p) {
            final title = kChannelPermissionTitles[p] ?? p;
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
                '/channel_demote ${widget.channel} @${widget.member}',
              );
              if (mounted) Navigator.pop(context);
            },
          ),
        ],
      ),
    );
  }
}
