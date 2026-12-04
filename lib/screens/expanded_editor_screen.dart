import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class ExpandedEditorScreen extends StatefulWidget {
  final TextEditingController controller;
  final void Function(String text) onSendMessage;

  const ExpandedEditorScreen({
    super.key,
    required this.controller,
    required this.onSendMessage,
  });

  @override
  State<ExpandedEditorScreen> createState() => _ExpandedEditorScreenState();
}

class _ExpandedEditorScreenState extends State<ExpandedEditorScreen> {
  final FocusNode _focusNode = FocusNode();

  static const int _maxSize = 64 * 1024;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onTextChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focusNode.requestFocus();
      widget.controller.selection = TextSelection.collapsed(
        offset: widget.controller.text.length,
      );
    });
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    _focusNode.dispose();
    super.dispose();
  }

  void _wrapSelection(
    String prefix,
    String suffix, {
    String placeholder = 'текст',
  }) {
    final text = widget.controller.text;
    final sel = widget.controller.selection;
    if (!sel.isValid) {
      final insert = '$prefix$placeholder$suffix';
      widget.controller.text = text + insert;
      widget.controller.selection = TextSelection.collapsed(
        offset: text.length + prefix.length + placeholder.length,
      );
      return;
    }
    final selected = sel.textInside(text);
    final before = text.substring(0, sel.start);
    final after = text.substring(sel.end);
    final insert =
        selected.isEmpty ? '$prefix$placeholder$suffix' : '$prefix$selected$suffix';
    widget.controller.text = before + insert + after;
    final newOffset = selected.isEmpty
        ? before.length + prefix.length + placeholder.length
        : before.length + insert.length;
    widget.controller.selection = TextSelection.collapsed(offset: newOffset);
  }

  void _insertLink() {
    final text = widget.controller.text;
    final sel = widget.controller.selection;
    final selected = sel.isValid ? sel.textInside(text) : '';
    final label = selected.isEmpty ? 'текст' : selected;
    final insert = '[$label](https://)';
    if (sel.isValid) {
      final before = text.substring(0, sel.start);
      final after = text.substring(sel.end);
      widget.controller.text = before + insert + after;
      widget.controller.selection = TextSelection.collapsed(
        offset: before.length + insert.length,
      );
    } else {
      widget.controller.text = text + insert;
      widget.controller.selection = TextSelection.collapsed(
        offset: text.length + insert.length,
      );
    }
  }

  /// Спрашивает число колонок и вставляет заготовку Markdown-таблицы.
  void _showInsertTableDialog() {
    final countCtrl = TextEditingController(text: '2');
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Количество колонок'),
        content: TextField(
          controller: countCtrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'Например: 3'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          ElevatedButton(
            onPressed: () {
              final count = int.tryParse(countCtrl.text);
              if (count != null && count > 0 && count <= 10) {
                Navigator.pop(ctx);
                _insertTable(count);
              } else {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('Введите число от 1 до 10')),
                );
              }
            },
            child: const Text('Вставить'),
          ),
        ],
      ),
    );
  }

  void _insertTable(int columns) {
    final headers = List.generate(columns, (i) => 'Заголовок ${i + 1}');
    final separators = List.generate(columns, (i) => '---');
    final cells = List.generate(columns, (i) => 'Текст');

    final headerRow = '| ${headers.join(' | ')} |';
    final separatorRow = '| ${separators.join(' | ')} |';
    final cellRow = '| ${cells.join(' | ')} |';

    final table = '\n$headerRow\n$separatorRow\n$cellRow\n';

    final text = widget.controller.text;
    final sel = widget.controller.selection;
    if (sel.isValid) {
      final before = text.substring(0, sel.start);
      final after = text.substring(sel.end);
      widget.controller.text = before + table + after;
      widget.controller.selection =
          TextSelection.collapsed(offset: before.length + table.length);
    } else {
      widget.controller.text = text + table;
      widget.controller.selection =
          TextSelection.collapsed(offset: widget.controller.text.length);
    }
  }
  /// Ставит префикс в начало текущей строки (заголовки, списки, цитата).
  void _prefixLine(String prefix) {
    final text = widget.controller.text;
    final sel = widget.controller.selection;
    final offset = sel.isValid ? sel.start : text.length;
    final lineStart = text.lastIndexOf('\n', offset - 1) + 1;
    final before = text.substring(0, lineStart);
    final after = text.substring(lineStart);
    widget.controller.text = '$before$prefix$after';
    widget.controller.selection = TextSelection.collapsed(
      offset: offset + prefix.length,
    );
  }

  void _closeAndSave() {
    Navigator.pop(context);
  }

  void _send() {
    final text = widget.controller.text;
    if (text.trim().isEmpty) return;
    widget.onSendMessage(text);
    widget.controller.clear();
    Navigator.pop(context);
  }

  Widget _toolButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return IconButton(
      icon: Icon(icon, size: 20),
      tooltip: tooltip,
      onPressed: onPressed,
      visualDensity: VisualDensity.compact,
    );
  }

  Widget _buildMarkdownToolbar() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _toolButton(
            icon: Icons.format_bold,
            tooltip: 'Жирный',
            onPressed: () => _wrapSelection('**', '**', placeholder: 'жирный'),
          ),
          _toolButton(
            icon: Icons.format_italic,
            tooltip: 'Курсив',
            onPressed: () => _wrapSelection('*', '*', placeholder: 'курсив'),
          ),
          _toolButton(
            icon: Icons.format_strikethrough,
            tooltip: 'Зачёркнутый',
            onPressed: () => _wrapSelection('~~', '~~', placeholder: 'зачёркнутый'),
          ),
          _toolButton(
            icon: Icons.code,
            tooltip: 'Код',
            onPressed: () => _wrapSelection('`', '`', placeholder: 'код'),
          ),
          _toolButton(
            icon: Icons.data_object,
            tooltip: 'Блок кода',
            onPressed: () => _wrapSelection('\n```\n', '\n```\n', placeholder: 'код'),
          ),
          const VerticalDivider(width: 12),
          _toolButton(
            icon: Icons.title,
            tooltip: 'Заголовок',
            onPressed: () => _prefixLine('# '),
          ),
          _toolButton(
            icon: Icons.format_quote,
            tooltip: 'Цитата',
            onPressed: () => _prefixLine('> '),
          ),
          _toolButton(
            icon: Icons.format_list_bulleted,
            tooltip: 'Список',
            onPressed: () => _prefixLine('- '),
          ),
          _toolButton(
            icon: Icons.format_list_numbered,
            tooltip: 'Нумерованный список',
            onPressed: () => _prefixLine('1. '),
          ),
          _toolButton(
            icon: Icons.link,
            tooltip: 'Ссылка',
            onPressed: _insertLink,
          ),
          _toolButton(
            icon: Icons.table_chart,
            tooltip: 'Таблица',
            onPressed: _showInsertTableDialog,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final text = widget.controller.text;
    final byteSize = utf8.encode(text).length;
    final isOverLimit = byteSize > _maxSize;
    final sizeStr = (byteSize / 1024).toStringAsFixed(1);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Редактор'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: _closeAndSave,
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            _buildMarkdownToolbar(),
            const Divider(height: 1),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: TextField(
                  controller: widget.controller,
                  focusNode: _focusNode,
                  maxLines: null,
                  expands: true,
                  textAlignVertical: TextAlignVertical.top,
                  keyboardType: TextInputType.multiline,
                  textInputAction: TextInputAction.newline,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 15),
                  decoration: const InputDecoration(
                    hintText: 'Введите текст в Markdown...',
                    border: InputBorder.none,
                  ),
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: Colors.grey[300]!)),
              ),
              child: Row(
                children: [
                  Text(
                    'Размер: $sizeStr КБ / 64 КБ',
                    style: TextStyle(
                      fontSize: 10,
                      color: isOverLimit ? Colors.red : Colors.grey,
                    ),
                  ),
                  const Spacer(),
                  ElevatedButton.icon(
                    onPressed: isOverLimit || text.trim().isEmpty ? null : _send,
                    icon: const Icon(Icons.send, size: 18),
                    label: const Text('Отправить'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
