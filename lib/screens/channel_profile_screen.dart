import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/channel_state.dart';
import '../services/protocol.dart';
import '../services/websocket_service.dart';
import 'channel_settings_screen.dart';

/// Профиль канала: название, создатель и список подписчиков.
/// Карандаш в правом верхнем углу ведёт в настройки канала.
/// Список подписчиков сервер отдаёт только администрации канала.
class ChannelProfileScreen extends StatefulWidget {
  final WebSocketService wsService;
  final String channel;

  const ChannelProfileScreen({
    super.key,
    required this.wsService,
    required this.channel,
  });

  @override
  State<ChannelProfileScreen> createState() => _ChannelProfileScreenState();
}

class _ChannelProfileScreenState extends State<ChannelProfileScreen> {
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
      // Пакеты другого рода игнорируем.
    }
  }

  void _request() {
    setState(() => _loading = true);
    widget.wsService.sendCommand('/channel_state $_channel');
  }

  Future<void> _openSettings() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ChannelSettingsScreen(
          wsService: widget.wsService,
          channel: _channel,
        ),
      ),
    );
    if (mounted) _request();
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Профиль канала'),
        actions: [
          IconButton(
            tooltip: state?.canManage == true
                ? 'Настройки канала'
                : 'Настройки доступны администрации',
            icon: const Icon(Icons.edit),
            onPressed: _openSettings,
          ),
          IconButton(
            tooltip: 'Обновить',
            icon: const Icon(Icons.refresh),
            onPressed: _request,
          ),
        ],
      ),
      body: _buildBody(state),
    );
  }

  Widget _buildBody(ChannelState? state) {
    if (_loading && state == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (state == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Нет данных о канале'),
            const SizedBox(height: 12),
            FilledButton(onPressed: _request, child: const Text('Повторить')),
          ],
        ),
      );
    }

    final name = state.channel.isEmpty ? _channel : state.channel;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Center(
          child: CircleAvatar(
            radius: 44,
            child: Text(
              _initials(name),
              style: const TextStyle(fontSize: 30),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          name,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 6),
        Text(
          state.isSubscribed ? 'Вы подписаны' : 'Вы не подписаны',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 20),
        const Divider(),
        const SizedBox(height: 8),
        Row(
          children: [
            const Icon(Icons.people_outline, size: 20),
            const SizedBox(width: 8),
            Text(
              state.canManage
                  ? 'Участники (${state.membersCount})'
                  : 'Участники',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (!state.canManage)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Список участников может смотреть только администрация канала',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).hintColor,
                  ),
            ),
          )
        else if (state.members.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'Подписчиков пока нет',
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: Theme.of(context).hintColor,
                  ),
            ),
          )
        else
          ...state.members.map(
            (m) => ListTile(
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(
                child: Text(
                  m.username.isEmpty ? '?' : m.username[0].toUpperCase(),
                ),
              ),
              title: Text('@${m.username}'),
              subtitle: Text(
                m.isOwner
                    ? 'Создатель'
                    : (m.role == 'admin' ? 'Админ' : 'Подписчик'),
              ),
            ),
          ),
      ],
    );
  }

  String _initials(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return '?';
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.length >= 2 && parts[1].isNotEmpty) {
      return '${parts[0][0]}${parts[1][0]}'.toUpperCase();
    }
    return trimmed[0].toUpperCase();
  }
}
