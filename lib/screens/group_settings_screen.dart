import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/group_state.dart';
import '../services/protocol.dart';
import '../services/websocket_service.dart';
import 'group_admin_section.dart';
import 'group_members_section.dart';
import 'group_permissions_section.dart';

/// Настройки группы: имя, ссылка и три раздела — администрация,
/// разрешения, участники.
class GroupSettingsScreen extends StatefulWidget {
  final WebSocketService wsService;
  final String group;
  final String myUsername;

  const GroupSettingsScreen({
    super.key,
    required this.wsService,
    required this.group,
    required this.myUsername,
  });

  @override
  State<GroupSettingsScreen> createState() => _GroupSettingsScreenState();
}

class _GroupSettingsScreenState extends State<GroupSettingsScreen> {
  late String _group;
  GroupState? _state;
  StreamSubscription<Uint8List>? _sub;
  bool _loading = true;

  late final TextEditingController _nameCtrl;
  late final TextEditingController _linkCtrl;
  bool _nameDirty = false;
  bool _linkDirty = false;

  @override
  void initState() {
    super.initState();
    _group = widget.group.replaceFirst(RegExp(r'^[#&]'), '');
    _nameCtrl = TextEditingController();
    _linkCtrl = TextEditingController();
    _sub = widget.wsService.onMessage.listen(_onPacket);
    _request();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _nameCtrl.dispose();
    _linkCtrl.dispose();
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
        if (!_nameDirty) _nameCtrl.text = incoming.groupName;
        if (!_linkDirty) _linkCtrl.text = incoming.group;
      });
    } catch (_) {
      // Прочие пакеты не относятся к этому экрану.
    }
  }

  void _request() {
    widget.wsService.sendCommand('/group_state $_group');
  }

  Future<void> _saveName() async {
    final value = _nameCtrl.text.trim();
    if (value.isEmpty) return;
    await widget.wsService.sendCommand('/group_rename $_group $value');
    if (!mounted) return;
    setState(() => _nameDirty = false);
    _request();
  }

  Future<void> _saveLink() async {
    final value = _linkCtrl.text.trim().replaceFirst(RegExp(r'^#'), '');
    if (value.isEmpty) return;
    await widget.wsService.sendCommand('/group_setlink $_group $value');
    if (!mounted) return;
    setState(() => _linkDirty = false);
    _request();
  }

  @override
  Widget build(BuildContext context) {
    final state = _state;
    final canManage = state?.canManage == true;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Настройки группы'),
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
                _sectionTitle('Название и ссылка'),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Column(
                    children: [
                      TextField(
                        controller: _nameCtrl,
                        enabled: canManage,
                        decoration: InputDecoration(
                          labelText: 'Название группы',
                          border: const OutlineInputBorder(),
                          suffixIcon: canManage && _nameDirty
                              ? IconButton(
                                  icon: const Icon(Icons.check),
                                  onPressed: _saveName,
                                )
                              : null,
                        ),
                        onChanged: (_) => setState(() => _nameDirty = true),
                        onSubmitted: (_) => _saveName(),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _linkCtrl,
                        enabled: canManage,
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(
                            RegExp(r'[A-Za-z0-9_]'),
                          ),
                        ],
                        decoration: InputDecoration(
                          labelText: 'Краткая ссылка',
                          prefixText: '#',
                          helperText: 'Латиница, цифры и _, 3-32 символа',
                          border: const OutlineInputBorder(),
                          suffixIcon: canManage && _linkDirty
                              ? IconButton(
                                  icon: const Icon(Icons.check),
                                  onPressed: _saveLink,
                                )
                              : null,
                        ),
                        onChanged: (_) => setState(() => _linkDirty = true),
                        onSubmitted: (_) => _saveLink(),
                      ),
                    ],
                  ),
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.shield_outlined),
                  title: const Text('Администрация'),
                  subtitle: const Text('Создатель и админы группы'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: state == null
                      ? null
                      : () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => GroupAdminSection(
                                wsService: widget.wsService,
                                state: state,
                                myUsername: widget.myUsername,
                                onChanged: _request,
                              ),
                            ),
                          ),
                ),
                ListTile(
                  leading: const Icon(Icons.tune),
                  title: const Text('Разрешения'),
                  subtitle: const Text('Что разрешено обычным участникам'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: state == null
                      ? null
                      : () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => GroupPermissionsSection(
                                wsService: widget.wsService,
                                state: state,
                                onChanged: _request,
                              ),
                            ),
                          ),
                ),
                ListTile(
                  leading: const Icon(Icons.people_outline),
                  title: const Text('Участники'),
                  subtitle: Text(
                    state == null
                        ? ''
                        : '${state.members.length} чел. · '
                            '${state.membersVisible ? "виден всем" : "виден администрации"}',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: state == null
                      ? null
                      : () => Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => GroupMembersSection(
                                wsService: widget.wsService,
                                state: state,
                                myUsername: widget.myUsername,
                                onChanged: _request,
                              ),
                            ),
                          ),
                ),
                if (canManage) ...[
                  const Divider(),
                  SwitchListTile(
                    secondary: const Icon(Icons.visibility_outlined),
                    title: const Text('Список участников виден всем'),
                    subtitle: const Text(
                      'Выключите, чтобы участники видели только администрацию',
                    ),
                    value: state?.membersVisible ?? true,
                    onChanged: (v) {
                      widget.wsService.sendCommand(
                        '/group_members_visible $_group ${v ? "on" : "off"}',
                      );
                      _request();
                    },
                  ),
                ],
              ],
            ),
    );
  }

  Widget _sectionTitle(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Text(
          text,
          style: Theme.of(context).textTheme.labelLarge,
        ),
      );
}
