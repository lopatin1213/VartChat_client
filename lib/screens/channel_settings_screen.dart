import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/channel_state.dart';
import '../services/protocol.dart';
import '../services/websocket_service.dart';
import 'channel_admin_section.dart';
import 'channel_members_section.dart';
import 'channel_permissions_section.dart';

/// Настройки канала: администрация, разрешения и подписчики.
/// Аналог настроек группы для каналов.
class ChannelSettingsScreen extends StatefulWidget {
  final WebSocketService wsService;
  final String channel;

  const ChannelSettingsScreen({
    super.key,
    required this.wsService,
    required this.channel,
  });

  @override
  State<ChannelSettingsScreen> createState() => _ChannelSettingsScreenState();
}

class _ChannelSettingsScreenState extends State<ChannelSettingsScreen> {
  late String _channel;
  ChannelState? _state;
  StreamSubscription<Uint8List>? _sub;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _channel = widget.channel.replaceFirst(RegExp(r'^[&#]'), '');
    _sub = widget.wsService.onMessage.listen(_onPacket);
    _request();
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
      if (incoming.channel.toLowerCase() != _channel.toLowerCase()) return;
      if (!mounted) return;
      setState(() {
        _state = incoming;
        _loading = false;
      });
    } catch (_) {
      // Прочие пакеты не относятся к этому экрану.
    }
  }

  void _request() {
    widget.wsService.sendCommand('/channel_state $_channel');
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Настройки канала'),
        actions: [
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh),
            onPressed: _request,
          ),
        ],
      ),
      body: _loading && state == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                ListTile(
                  leading: const Icon(Icons.campaign_outlined),
                  title: Text(state?.channel ?? _channel),
                  subtitle: const Text('Канал'),
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.shield_outlined),
                  title: const Text('Администрация'),
                  subtitle: const Text('Создатель и админы канала'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: state == null
                      ? null
                      : () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => ChannelAdminSection(
                                wsService: widget.wsService,
                                state: state,
                                onChanged: _request,
                              ),
                            ),
                          );
                          _request();
                        },
                ),
                ListTile(
                  leading: const Icon(Icons.tune),
                  title: const Text('Разрешения'),
                  subtitle: const Text('Что разрешено подписчикам'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: state == null
                      ? null
                      : () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => ChannelPermissionsSection(
                                wsService: widget.wsService,
                                state: state,
                                onChanged: _request,
                              ),
                            ),
                          );
                          _request();
                        },
                ),
                ListTile(
                  leading: const Icon(Icons.people_outline),
                  title: const Text('Подписчики'),
                  subtitle: Text(
                    state == null
                        ? ''
                        : '${state.membersCount} чел.',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: state == null
                      ? null
                      : () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => ChannelMembersSection(
                                wsService: widget.wsService,
                                state: state,
                                onChanged: _request,
                              ),
                            ),
                          );
                          _request();
                        },
                ),
                const Divider(),
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Создатель канала имеет все права всегда, '
                    'независимо от этих настроек.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
    );
  }
}
