import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'chat_screen.dart';

/// Одна находка поиска по людям/группам/каналам.
typedef SearchHit = ({String kind, String key, String title, String subtitle});

/// Единый поиск: люди, группы, каналы и сообщения.
/// По людям/группам/каналам возвращает ключ чата (`@user`, `#группа`,
/// `&канал`).
class EntitySearchScreen extends StatefulWidget {
  final List<SearchHit> users;
  final List<SearchHit> groups;
  final List<SearchHit> channels;
  final Map<String, List<ChatMsg>> messages;
  final void Function(String query) onRemoteSearch;

  const EntitySearchScreen({
    super.key,
    required this.users,
    required this.groups,
    required this.channels,
    required this.messages,
    required this.onRemoteSearch,
  });

  @override
  State<EntitySearchScreen> createState() => _EntitySearchScreenState();
}

class _EntitySearchScreenState extends State<EntitySearchScreen> {
  final _controller = TextEditingController();
  String _query = '';
  int _tab = 0;

  static const _tabs = ['Все', 'Люди', 'Группы', 'Каналы', 'Сообщения'];

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _entityMatches(SearchHit hit, String q) {
    if (q.isEmpty) return true;
    return hit.title.toLowerCase().contains(q) ||
        hit.subtitle.toLowerCase().contains(q) ||
        hit.key.toLowerCase().contains(q);
  }

  List<SearchHit> _entities() {
    final q = _query.trim().toLowerCase();
    final all = <SearchHit>[
      for (final u in widget.users)
        (kind: 'user', key: u.key, title: u.title, subtitle: u.subtitle),
      for (final g in widget.groups)
        (kind: 'group', key: g.key, title: g.title, subtitle: g.subtitle),
      for (final c in widget.channels)
        (kind: 'channel', key: c.key, title: c.title, subtitle: c.subtitle),
    ];
    return all.where((h) => _entityMatches(h, q)).toList()
      ..sort((a, b) => a.title.toLowerCase().compareTo(
            b.title.toLowerCase(),
          ));
  }

  List<({String chat, ChatMsg msg})> _messages() {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return const [];
    final found = <({String chat, ChatMsg msg})>[];
    widget.messages.forEach((chat, list) {
      for (final m in list) {
        if (m.text.toLowerCase().contains(q)) {
          found.add((chat: chat, msg: m));
        }
      }
    });
    found.sort((a, b) => b.msg.timestamp.compareTo(a.msg.timestamp));
    return found.take(200).toList();
  }

  String _chatTitle(String chat) => chat.replaceFirst(RegExp(r'^[#&]'), '');

  String _msgSubtitle(({String chat, ChatMsg msg}) r) {
    final when = DateFormat('dd.MM.yyyy HH:mm').format(
      DateTime.fromMillisecondsSinceEpoch(r.msg.timestamp * 1000),
    );
    return '${_chatTitle(r.chat)} · ${_senderName(r.msg.sender)} · $when';
  }

  /// Отображаемое имя отправителя (display_name), а не username.
  String _senderName(String username) {
    for (final u in widget.users) {
      if (u.key == username) return u.title;
    }
    return username;
  }

  @override
  Widget build(BuildContext context) {
    final tabLabel = _tabs[_tab];
    final entities = _entities();
    final messages = _messages();

    final searchInput = Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
      child: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(
          hintText: 'Имя, ссылка, название или текст сообщения',
          prefixIcon: Icon(Icons.search),
          filled: true,
          isDense: true,
          border: OutlineInputBorder(),
        ),
        onChanged: (v) => setState(() => _query = v),
      ),
    );

    return DefaultTabController(
      length: _tabs.length,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Поиск'),
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(128),
            child: Column(
              children: [
                searchInput,
                TabBar(
                  isScrollable: true,
                  onTap: (i) => setState(() => _tab = i),
                  tabs: _tabs.map((t) => Tab(text: t)).toList(),
                ),
              ],
            ),
          ),
          actions: [
            IconButton(
              tooltip: 'Искать на сервере',
              icon: const Icon(Icons.cloud_download_outlined),
              onPressed: () {
                final q = _controller.text.trim();
                if (q.isNotEmpty) widget.onRemoteSearch(q);
              },
            ),
          ],
        ),
        body: _buildBody(tabLabel, entities, messages),
      ),
    );
  }

  Widget _buildBody(
    String tab,
    List<SearchHit> entities,
    List<({String chat, ChatMsg msg})> messages,
  ) {
    // Вкладка «Все»: сообщения сверху, потом люди/группы/каналы.
    if (tab == 'Все') {
      final showMsgs = _query.trim().isNotEmpty && messages.isNotEmpty;
      final showEntities = entities.isNotEmpty;
      if (!showMsgs && !showEntities) {
        return _emptyHint();
      }
      // Сначала люди/группы/каналы, ниже — сообщения.
      final children = <Widget>[
        if (showEntities) ..._entitySection(entities, showUsers: true),
        if (showMsgs) ..._messageSection(messages),
      ];
      return ListView(children: children);
    }

    if (tab == 'Сообщения') {
      if (_query.trim().isEmpty) return _emptyHint();
      return messages.isEmpty
          ? const Center(child: Text('Ничего не найдено'))
          : ListView.separated(
              itemCount: messages.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final r = messages[i];
                return ListTile(
                  dense: true,
                  title: Text(
                    r.msg.text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(_msgSubtitle(r)),
                  onTap: () =>
                      Navigator.pop(context, 'msg:${r.chat}:${r.msg.id}'),
                );
              },
            );
    }

    // Люди / Группы / Каналы.
    final List<SearchHit> items;
    final IconData icon;
    if (tab == 'Люди') {
      items = entities
          .where((e) => e.kind == 'user')
          .toList();
      icon = Icons.person;
    } else if (tab == 'Группы') {
      items = entities.where((e) => e.kind == 'group').toList();
      icon = Icons.group;
    } else {
      items = entities.where((e) => e.kind == 'channel').toList();
      icon = Icons.campaign;
    }
    if (items.isEmpty) {
      return const Center(child: Text('Ничего не найдено'));
    }
    return ListView.separated(
      itemCount: items.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final hit = items[i];
        return ListTile(
          leading: CircleAvatar(child: Icon(icon, size: 20)),
          title: Text(hit.title),
          subtitle: Text(hit.subtitle),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.pop(context, hit.key),
        );
      },
    );
  }

  Widget _emptyHint() {
    return const Center(
      child: Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          'Ищите людей, группы, каналы и сообщения. '
          'Кнопка «облако» ищет по серверу — результат придёт '
          'системным сообщением в чат.',
          textAlign: TextAlign.center,
        ),
      ),
    );
  }

  List<Widget> _entitySection(List<SearchHit> items, {required bool showUsers}) {
    if (items.isEmpty) return const [];
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(
          'Люди · группы · каналы · ${items.length}',
          style: Theme.of(context).textTheme.labelLarge,
        ),
      ),
      ...items.map(
        (hit) => ListTile(
          leading: CircleAvatar(
            child: Icon(
              hit.kind == 'user'
                  ? Icons.person
                  : (hit.kind == 'group' ? Icons.group : Icons.campaign),
              size: 20,
            ),
          ),
          title: Text(hit.title),
          subtitle: Text(hit.subtitle),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.pop(context, hit.key),
        ),
      ),
      const Divider(height: 1),
    ];
  }

  List<Widget> _messageSection(List<({String chat, ChatMsg msg})> messages) {
    return [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
        child: Text(
          'Сообщения · ${messages.length}',
          style: Theme.of(context).textTheme.labelLarge,
        ),
      ),
      ...messages.map(
        (r) => ListTile(
          dense: true,
          title: Text(r.msg.text, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(_msgSubtitle(r)),
          onTap: () => Navigator.pop(context, 'msg:${r.chat}:${r.msg.id}'),
        ),
      ),
      const Divider(height: 1),
    ];
  }
}