import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'chat_screen.dart';

class MessageSearchScreen extends StatefulWidget {
  final Map<String, List<ChatMsg>> messages;
  final void Function(String query) onRemoteSearch;

  const MessageSearchScreen({
    super.key,
    required this.messages,
    required this.onRemoteSearch,
  });

  @override
  State<MessageSearchScreen> createState() => _MessageSearchScreenState();
}

class _MessageSearchScreenState extends State<MessageSearchScreen> {
  final _controller = TextEditingController();
  List<({String chat, ChatMsg msg})> _results = const [];
  bool _searched = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  String _chatTitle(String chat) => chat.replaceFirst(RegExp(r'^[#&]'), '');

  void _search(String raw) {
    final q = raw.trim().toLowerCase();
    if (q.isEmpty) {
      setState(() {
        _results = const [];
        _searched = false;
      });
      return;
    }
    final found = <({String chat, ChatMsg msg})>[];
    widget.messages.forEach((chat, list) {
      for (final m in list) {
        if (m.text.toLowerCase().contains(q)) {
          found.add((chat: chat, msg: m));
        }
      }
    });
    found.sort((a, b) => b.msg.timestamp.compareTo(a.msg.timestamp));
    setState(() {
      _results = found.take(200).toList();
      _searched = true;
    });
  }

  String _subtitle(({String chat, ChatMsg msg}) r) {
    final when = DateFormat('dd.MM.yyyy HH:mm').format(
      DateTime.fromMillisecondsSinceEpoch(r.msg.timestamp * 1000),
    );
    return '${_chatTitle(r.chat)} · ${r.msg.sender} · $when';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Поиск по сообщениям'),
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
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _controller,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Что искать',
                hintText: 'Слово или фраза',
                border: OutlineInputBorder(),
                prefixIcon: Icon(Icons.search),
              ),
              onChanged: _search,
              onSubmitted: _search,
            ),
          ),
          Expanded(child: _buildResults()),
        ],
      ),
    );
  }

  Widget _buildResults() {
    if (!_searched) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text(
            'Поиск идёт по загруженным сообщениям. '
            'Кнопка «облако» ищет по всему серверу — '
            'результат придёт системным сообщением в чат.',
            textAlign: TextAlign.center,
          ),
        ),
      );
    }
    if (_results.isEmpty) {
      return const Center(child: Text('Ничего не найдено'));
    }
    return ListView.separated(
      itemCount: _results.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, i) {
        final r = _results[i];
        return ListTile(
          dense: true,
          title: Text(r.msg.text, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle: Text(_subtitle(r)),
        );
      },
    );
  }
}
