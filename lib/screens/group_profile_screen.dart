import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../models/group_state.dart';
import '../services/protocol.dart';
import '../services/websocket_service.dart';
import 'group_settings_screen.dart';

/// Профиль группы: название, краткая ссылка, описание.
/// Карандаш в правом верхнем углу ведёт в настройки.
class GroupProfileScreen extends StatefulWidget {
  final WebSocketService wsService;
  final String group;
  final String myUsername;

  /// Отдаёт полученное состояние наружу: данные отдельной группы
  /// сильнее общего списка, поэтому родитель обновляет по ним кэш.
  final void Function(GroupState state)? onState;

  const GroupProfileScreen({
    super.key,
    required this.wsService,
    required this.group,
    required this.myUsername,
    this.onState,
  });

  @override
  State<GroupProfileScreen> createState() => _GroupProfileScreenState();
}

class _GroupProfileScreenState extends State<GroupProfileScreen> {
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
      if (parsed.type != Protocol.MSG_TYPE_GROUP_STATE) return;
      final incoming = GroupState.parse(parsed.payload);
      if (!mounted) return;
      setState(() {
        _state = incoming;
        _loading = false;
        _error = null;
      });
      // Данные группы сильнее общего списка — отдаём их родителю.
      widget.onState?.call(incoming);
    } catch (_) {
      // Пакеты другого рода игнорируем.
    }
  }

  void _request() {
    setState(() {
      _loading = true;
      _error = null;
    });
    widget.wsService.sendCommand('/group_state $_group');
  }

  Future<void> _openSettings() async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => GroupSettingsScreen(
          wsService: widget.wsService,
          group: _group,
          myUsername: widget.myUsername,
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
        title: const Text('Профиль группы'),
        actions: [
          IconButton(
            tooltip: state?.canManage == true
                ? 'Настройки группы'
                : 'Настройки доступны администрации',
            icon: const Icon(Icons.edit),
            onPressed: _openSettings,
          ),
        ],
      ),
      body: _buildBody(state),
    );
  }

  Widget _buildBody(GroupState? state) {
    if (_loading && state == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_error!),
            const SizedBox(height: 12),
            FilledButton(onPressed: _request, child: const Text('Повторить')),
          ],
        ),
      );
    }
    if (state == null) {
      return const Center(child: Text('Нет данных о группе'));
    }

    final description = state.description.trim();
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Center(
          child: CircleAvatar(
            radius: 44,
            child: Text(
              _initials(state.groupName.isEmpty ? _group : state.groupName),
              style: const TextStyle(fontSize: 30),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          state.groupName.isEmpty ? _group : state.groupName,
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 6),
        Text(
          'ссылка: ${state.group}',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 20),
        if (description.isEmpty)
          Text(
            'Описание не задано',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).hintColor,
                ),
          )
        else
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(description),
            ),
          ),
        const SizedBox(height: 20),
        const Divider(),
        const SizedBox(height: 8),
        Row(
          children: [
            const Icon(Icons.people_outline, size: 20),
            const SizedBox(width: 8),
            Text(
              state.members.isEmpty && !state.membersVisible
                  ? 'Участники'
                  : 'Участники (${state.members.length})',
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (state.members.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              state.membersVisible
                  ? 'В группе нет участников'
                  : 'Список участников скрыт настройками группы',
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
                m.role == 'owner'
                    ? 'Создатель'
                    : (m.role == 'admin' ? 'Админ' : 'Участник'),
              ),
            ),
          ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          icon: const Icon(Icons.refresh),
          label: const Text('Обновить'),
          onPressed: _request,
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
