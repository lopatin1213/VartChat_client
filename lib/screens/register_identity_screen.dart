import 'dart:async';

import 'package:flutter/material.dart';

/// Второй шаг регистрации: идентификация аккаунта.
///
/// Телефон и пароль вводятся на предыдущем экране и приходят сюда готовыми.
/// Экран собирает username/имя/фамилию и возвращает их вызывающему
/// через [Navigator.pop] в виде [IdentityData].
class RegisterIdentityScreen extends StatefulWidget {
  const RegisterIdentityScreen({
    super.key,
    required this.phone,
    this.checkUsername,
  });

  final String phone;

  /// Проверка занятости username на сервере.
  /// Возвращает 'free', 'taken', 'invalid' или 'error'.
  final Future<String> Function(String username)? checkUsername;

  @override
  State<RegisterIdentityScreen> createState() => _RegisterIdentityScreenState();
}

/// Результат второго шага регистрации.
class IdentityData {
  const IdentityData({
    required this.username,
    required this.firstName,
    required this.lastName,
  });

  final String username;
  final String firstName;
  final String lastName;
}

class _RegisterIdentityScreenState extends State<RegisterIdentityScreen> {
  final _usernameController = TextEditingController();
  final _firstNameController = TextEditingController();
  final _lastNameController = TextEditingController();

  String? _error;

  Timer? _usernameDebounce;
  String? _usernameStatus; // null | 'checking' | 'free' | 'taken' | 'invalid' | 'error'
  String? _usernameStatusText;
  int _checkSeq = 0;

  static final _usernamePattern = RegExp(r'^[A-Za-z0-9_]{3,32}$');

  @override
  void dispose() {
    _usernameDebounce?.cancel();
    _usernameController.dispose();
    _firstNameController.dispose();
    _lastNameController.dispose();
    super.dispose();
  }

  void _scheduleUsernameCheck(String value) {
    _usernameDebounce?.cancel();
    final candidate = value.trim().replaceAll('@', '');

    if (candidate.isEmpty) {
      setState(() {
        _usernameStatus = null;
        _usernameStatusText = null;
      });
      return;
    }

    if (!_usernamePattern.hasMatch(candidate)) {
      setState(() {
        _usernameStatus = 'invalid';
        _usernameStatusText = '3–32 символа, только латиница, цифры и _';
      });
      return;
    }

    setState(() {
      _usernameStatus = 'checking';
      _usernameStatusText = 'Проверяю...';
    });

    final check = widget.checkUsername;
    if (check == null) return;

    _usernameDebounce = Timer(const Duration(seconds: 3), () async {
      final seq = ++_checkSeq;
      final verdict = await check(candidate);
      if (!mounted || seq != _checkSeq) return;
      setState(() {
        switch (verdict) {
          case 'free':
            _usernameStatus = 'free';
            _usernameStatusText = 'Username свободен';
          case 'taken':
            _usernameStatus = 'taken';
            _usernameStatusText = 'Username уже занят';
          case 'invalid':
            _usernameStatus = 'invalid';
            _usernameStatusText = '3–32 символа, только латиница, цифры и _';
          default:
            _usernameStatus = 'error';
            _usernameStatusText = 'Не удалось проверить';
        }
      });
    });
  }

  Future<void> _submit() async {
    final username = _usernameController.text.trim().replaceAll('@', '');
    final firstName = _firstNameController.text.trim();
    final lastName = _lastNameController.text.trim();

    String? error;
    if (username.isEmpty) {
      error = 'Username обязателен';
    } else if (!_usernamePattern.hasMatch(username)) {
      error = 'Username: 3–32 символа, только латиница, цифры и _, без @';
    } else if (firstName.isEmpty) {
      error = 'Укажите имя';
    } else if (lastName.isEmpty) {
      error = 'Укажите фамилию';
    }

    if (error != null) {
      setState(() => _error = error);
      return;
    }

    if (_usernameStatus == 'taken') {
      setState(() => _error = 'Username уже занят');
      return;
    }

    if (_usernameStatus != 'free') {
      final check = widget.checkUsername;
      if (check != null) {
        setState(() {
          _usernameStatus = 'checking';
          _usernameStatusText = 'Проверяю...';
          _error = null;
        });
        final verdict = await check(username);
        if (!mounted) return;
        if (verdict == 'taken') {
          setState(() {
            _usernameStatus = 'taken';
            _usernameStatusText = 'Username уже занят';
            _error = 'Username уже занят';
          });
          return;
        }
        setState(() {
          _usernameStatus = verdict == 'free' ? 'free' : 'error';
          _usernameStatusText =
              verdict == 'free' ? 'Username свободен' : 'Не удалось проверить';
        });
      }
    }

    if (!mounted) return;
    Navigator.pop(
      context,
      IdentityData(
        username: username,
        firstName: firstName,
        lastName: lastName,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Регистрация')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: AutofillGroup(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 12),
              Text(
                'Шаг 2 из 2',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Text(
                'Профиль',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 6),
              Text(
                'Телефон: ${widget.phone}',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 24),
              if (_error != null) ...[
                Text(
                  _error!,
                  style: const TextStyle(color: Colors.red),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
              ],
              TextField(
                controller: _usernameController,
                onChanged: _scheduleUsernameCheck,
                decoration: InputDecoration(
                  labelText: 'Username',
                  helperText: _usernameStatusText ??
                      'Без @, только латиница, цифры и _',
                  prefixText: '@',
                  helperStyle: TextStyle(
                    color: switch (_usernameStatus) {
                      'taken' || 'invalid' || 'error' => Colors.red,
                      'free' => Colors.green,
                      _ => null,
                    },
                  ),
                ),
                autofillHints: const [AutofillHints.username],
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _firstNameController,
                decoration: const InputDecoration(labelText: 'Имя'),
                autofillHints: const [AutofillHints.givenName],
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _lastNameController,
                decoration: const InputDecoration(labelText: 'Фамилия'),
                autofillHints: const [AutofillHints.familyName],
              ),
              const SizedBox(height: 32),
              ElevatedButton(
                onPressed: _submit,
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 50),
                ),
                child: const Text('Зарегистрироваться'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
