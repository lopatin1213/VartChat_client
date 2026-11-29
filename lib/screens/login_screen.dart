import 'dart:async';
import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_rustore_update/flutter_rustore_update.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../services/websocket_service.dart';
import '../services/storage_service.dart';
import '../services/protocol.dart';
import '../services/crypto_service.dart';
import '../services/database_service.dart';
import '../services/fcm_service.dart';
import '../models/message.dart';
import 'chat_list_screen.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _phoneController = TextEditingController();
  final _passwordController = TextEditingController();
  final _passwordRepeatController = TextEditingController();
  final _firstNameController = TextEditingController();
  final _lastNameController = TextEditingController();
  final _usernameController = TextEditingController();

  bool _isRegister = false;
  bool _isLoading = false;
  bool _isAgreed = false;
  String? _errorMessage;
  String _serverAddress = 'vartchat.alwaysdata.net';

  Timer? _usernameDebounce;
  String? _usernameStatus; // null | 'checking' | 'free' | 'taken' | 'invalid' | 'error'
  String? _usernameStatusText;
  bool _usernameBusy = false;

  final WebSocketService _wsService = WebSocketService();
  StreamSubscription? _subscription;
  final List<ChatMessage> _historyMessages = [];
  bool _authSuccess = false;
  String? _currentUsername;

  @override
  void initState() {
    super.initState();
    _initSequence();
  }

  Future<void> _initSequence() async {
    await _loadSavedServer();
    await _checkDebugServer();
    if (mounted) {
      await _tryRestoreSession();
    }
  }

  @override
  void dispose() {
    _usernameDebounce?.cancel();
    _phoneController.dispose();
    _passwordController.dispose();
    _passwordRepeatController.dispose();
    _firstNameController.dispose();
    _lastNameController.dispose();
    _usernameController.dispose();
    _subscription?.cancel();
    super.dispose();
  }

  Future<void> _checkDebugServer() async {
    if (!kDebugMode || !mounted) return;

    final String debugUrl = (Platform.isLinux || Platform.isWindows)
        ? 'localhost:8100'
        : 'ws://192.168.1.208:8100';

    const String prodUrl = 'vartchat.alwaysdata.net';

    final bool? useDebug = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Debug Mode'),
        content: Text('Использовать локальный сервер?\n\nДа: $debugUrl\nНет: $prodUrl'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Нет (Прод)'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Да (Локальный)'),
          ),
        ],
      ),
    );

    if (useDebug == null) return;

    final String newServer = useDebug ? debugUrl : prodUrl;

    if (_serverAddress != newServer) {
      await StorageService.clearAll();
      setState(() {
        _serverAddress = newServer;
        _errorMessage = null;
        _authSuccess = false;
        _historyMessages.clear();
      });
      await StorageService.saveServer(newServer);
    }
  }

  Future<void> _loadSavedServer() async {
    final savedServer = await StorageService.getServer();
    if (savedServer != null) {
      setState(() => _serverAddress = savedServer);
    }
  }

  Future<String> _getDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    const key = 'deviceId';
    String? deviceId = prefs.getString(key);
    if (deviceId == null) {
      deviceId = const Uuid().v4();
      await prefs.setString(key, deviceId);
    }
    return deviceId;
  }

  Future<String> _getDeviceName() async {
    final prefs = await SharedPreferences.getInstance();
    const key = 'deviceName';
    String? name = prefs.getString(key);

    if (name == null) {
      final deviceId = await _getDeviceId();
      final os = Platform.operatingSystem;
      String osName;
      switch (os) {
        case 'windows':
          osName = 'Windows PC';
          break;
        case 'android':
          osName = 'Android';
          break;
        case 'ios':
          osName = 'iPhone';
          break;
        case 'linux':
          osName = 'Linux';
          break;
        case 'macos':
          osName = 'macOS';
          break;
        default:
          osName = os;
      }
      name = '$osName (${deviceId.substring(0, 4)})';
      await prefs.setString(key, name);
    }
    return name;
  }

  Future<void> _tryRestoreSession() async {
    final savedToken = await StorageService.getToken();
    final savedUsername = await StorageService.getUsername();
    if (savedToken != null && savedUsername != null) {
      _currentUsername = savedUsername;
      _wsService.setCredentials(savedUsername, fcmToken: FcmService.token);
      try {
        await _connectAndAuth(restoreToken: savedToken);
      } catch (e) {
        print('[UI] Ошибка восстановления сессии: $e');
      }
    }
  }

  /// Планирует проверку занятости username через 5 секунд после последнего ввода.
  /// Повторный вызов сбрасывает таймер, поэтому запрос уходит только после паузы.
  void _scheduleUsernameCheck(String value) {
    _usernameDebounce?.cancel();
    final candidate = value.trim().replaceAll('@', '');
    if (candidate.isEmpty) {
      if (mounted) {
        setState(() {
          _usernameStatus = null;
          _usernameStatusText = null;
        });
      }
      return;
    }
    _usernameDebounce = Timer(const Duration(seconds: 5), () {
      _checkUsernameAvailability(candidate);
    });
  }

  /// Отправляет серверу /checkusername и обновляет статус под полем.
  /// Сервер отвечает строкой "checkusername|<status>|<text>".
  Future<void> _checkUsernameAvailability(String candidate) async {
    if (_usernameBusy || !mounted) return;
    final pattern = RegExp(r'^[A-Za-z0-9_]{3,32}$');
    if (!pattern.hasMatch(candidate)) {
      setState(() {
        _usernameStatus = 'invalid';
        _usernameStatusText = 'Только латиница, цифры и _, 3-32 символа';
      });
      return;
    }
    if (!_wsService.isConnected) {
      setState(() {
        _usernameStatus = 'error';
        _usernameStatusText = 'Нет соединения с сервером';
      });
      return;
    }

    _usernameBusy = true;
    setState(() {
      _usernameStatus = 'checking';
      _usernameStatusText = 'Проверяю...';
    });
    try {
      await _wsService.sendCommand('/checkusername $candidate');
    } catch (e) {
      print('[UI] checkusername error: $e');
    } finally {
      _usernameBusy = false;
    }
  }

  /// Возвращает текст ошибки или null, если данные корректны.
  /// Проверяется только регистрация: телефон в международном формате
  /// (начинается с +), username без '@' и спецсимволов, совпадение паролей.
  String? _validateRegistration(String phone, String password) {
    final phonePattern = RegExp(r'^\+\d{7,15}$');
    if (!phonePattern.hasMatch(phone)) {
      return 'Телефон должен быть в формате +7XXXXXXXXXX (с плюсом и только цифрами)';
    }

    final repeat = _passwordRepeatController.text.trim();
    if (repeat.isEmpty) {
      return 'Повторите пароль';
    }
    if (repeat != password) {
      return 'Пароли не совпадают';
    }

    final username = _usernameController.text.trim();
    if (username.isEmpty) {
      return 'Username обязателен';
    }
    final usernamePattern = RegExp(r'^[A-Za-z0-9_]{3,32}$');
    if (!usernamePattern.hasMatch(username)) {
      return 'Username: 3–32 символа, только латиница, цифры и _, без @ и спецсимволов';
    }

    final firstName = _firstNameController.text.trim();
    final lastName = _lastNameController.text.trim();
    if (firstName.isEmpty) {
      return 'Укажите имя';
    }
    if (lastName.isEmpty) {
      return 'Укажите фамилию';
    }
    return null;
  }

  Future<void> _connectAndAuth({String? restoreToken}) async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      if (!_wsService.isConnected) {
        await _wsService.connect(_serverAddress);
        final hsErr = await _wsService.performHandshake();
        if (hsErr != null) {
          await _wsService.disconnect();
          if (mounted) {
            if (Platform.isAndroid) {
              try {
                await RustoreUpdateClient.immediate();
                return;
              } catch (e) {
                print('[UI] RuStore immediate failed: $e');
              }
            }
            setState(() {
              _errorMessage = hsErr;
              _isLoading = false;
            });
            _showVersionDialog(hsErr);
          }
          return;
        }

        _subscription?.cancel();
        _subscription = _wsService.onMessage.listen(
          _handleIncomingMessage,
          onDone: () {
            if (mounted && _isLoading) {
              setState(() {
                _errorMessage = 'Соединение закрыто сервером';
                _isLoading = false;
              });
            }
          },
          onError: (e) {
            if (mounted && _isLoading) {
              setState(() {
                _errorMessage = 'Ошибка сети: $e';
                _isLoading = false;
              });
            }
          },
        );

        await StorageService.saveServer(_serverAddress);
      }

      if (restoreToken != null) {
        await _wsService.sendToken(restoreToken, fcmToken: FcmService.token)
            .timeout(const Duration(seconds: 7), onTimeout: () {
          throw Exception('Таймаут авторизации');
        });
      } else {
        final phone = _phoneController.text.trim();
        final password = _passwordController.text.trim();
        if (phone.isEmpty || password.isEmpty) {
          throw Exception('Телефон и пароль обязательны');
        }

        if (_isRegister) {
          final validationError = _validateRegistration(phone, password);
          if (validationError != null) {
            throw Exception(validationError);
          }
        }

        final deviceName = await _getDeviceName();

        if (_isRegister) {
          final firstName = _firstNameController.text.trim();
          final lastName = _lastNameController.text.trim();
          final username = _usernameController.text.trim();

          final phoneHash = CryptoService.hashPhone(phone);

          await _wsService.sendAuth(
            'register',
            phone,
            password,
            firstName: firstName.isEmpty ? null : firstName,
            lastName: lastName.isEmpty ? null : lastName,
            username: username.isEmpty ? null : username,
            device: deviceName,
            fcmToken: FcmService.token,
            phoneHash: phoneHash,
          );
        } else {
          await _wsService.sendAuth(
            'login',
            phone,
            password,
            device: deviceName,
            fcmToken: FcmService.token,
          );
        }
      }
    } catch (e) {
      print('[UI] Ошибка подключения/аутентификации: $e');
      if (mounted) {
        setState(() {
          _errorMessage = 'Ошибка: $e';
          _isLoading = false;
        });
      }
      if (!_wsService.isConnected) {
        _subscription?.cancel();
        _subscription = null;
      }
    }
  }

  void _showVersionDialog(String reason) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => AlertDialog(
        title: const Text('Несовместимая версия'),
        content: Text('Сервер сообщил: $reason\n\nОбновите приложение, чтобы продолжить.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Понятно'),
          ),
        ],
      ),
    );
  }

  void _handleIncomingMessage(Uint8List data) {
    try {
      final parsed = Protocol.parsePacket(data);
      final type = parsed.type;
      final payload = parsed.payload;

      if (type == Protocol.MSG_TYPE_LOGOUT) {
        final reason = Protocol.parseLogoutFromServer(payload);
        _subscription?.cancel();
        _subscription = null;
        StorageService.clearAll();
        DatabaseService.clearData();
        _wsService.disconnect();
        if (!mounted) return;
        setState(() {
          _errorMessage = reason;
          _isLoading = false;
        });
        return;
      }

      if (type == Protocol.MSG_TYPE_SYSTEM) {
        final text = Protocol.readString(payload, 0);

        if (text.startsWith('checkusername|')) {
          final parts = text.split('|');
          final status = parts.length > 1 ? parts[1] : 'error';
          String statusText;
          switch (status) {
            case 'free':
              statusText = 'Username свободен';
              break;
            case 'taken':
              statusText = 'Username уже занят';
              break;
            case 'invalid':
              statusText = parts.length > 2
                  ? parts[2]
                  : 'Only Latin letters, digits and _';
              statusText = 'Только латиница, цифры и _, 3–32 символа';
              break;
            default:
              statusText = parts.length > 2
                  ? 'Ошибка проверки: ${parts[2]}'
                  : 'Не удалось проверить username';
          }
          if (mounted) {
            setState(() {
              _usernameStatus = status;
              _usernameStatusText = statusText;
            });
          }
          return;
        }

        if (text.contains('Недействительный токен') ||
            text.contains('Ошибка восстановления') ||
            text.contains('Неверный телефон') ||
            text.contains('Сессия не найдена')) {
          _subscription?.cancel();
          _subscription = null;
          setState(() {
            _errorMessage = 'Ошибка: $text. Войдите заново.';
            _isLoading = false;
          });
          StorageService.clearAll();
          DatabaseService.clearData();
          _wsService.disconnect();
          return;
        }

        if (text.contains('Вы заблокированы')) {
          _subscription?.cancel();
          _subscription = null;
          setState(() {
            _errorMessage = text;
            _isLoading = false;
          });
          StorageService.clearAll();
          DatabaseService.clearData();
          _wsService.disconnect();
          return;
        }

        if (text.startsWith('Успех|') && !_authSuccess) {
          _authSuccess = true;
          TextInput.finishAutofillContext();
          _wsService.markAuthenticated();

          final parts = text.split('|');
          if (parts.length >= 4) {
            final userId = parts[1];
            final token = parts[2];
            final username = parts[3];
            _currentUsername = username;
            _wsService.setCredentials(username, fcmToken: FcmService.token);
            StorageService.saveToken(token);
            StorageService.saveUsername(username);
            StorageService.saveUserId(userId);

            Future.delayed(const Duration(milliseconds: 500), () async {
              _subscription?.cancel();
              _subscription = null;
              await DatabaseService.clearData();
              _historyMessages.sort((a, b) => a.timestamp.compareTo(b.timestamp));
              for (var msg in _historyMessages) {
                DatabaseService.saveMessage(msg);
              }

              if (mounted) {
                Navigator.pushReplacement(
                  context,
                  MaterialPageRoute(
                    builder: (_) => ChatListScreen(
                      wsService: _wsService,
                      username: username,
                    ),
                  ),
                );
              }
            });
          }
        }
      } else if (type == Protocol.MSG_TYPE_USER) {
        final parsedUser = Protocol.parseUserPacket(payload);
        final key = _wsService.sessionKey;
        if (key == null) return;

        try {
          CryptoService.decryptAesGcm(parsedUser.encrypted, key, parsedUser.nonce).then((plaintext) {
            final text = utf8.decode(plaintext, allowMalformed: true);
            final isMe = (parsedUser.sender == _currentUsername);
            final message = ChatMessage(
              id: parsedUser.msgId,
              sender: parsedUser.sender,
              recipient: parsedUser.recipient,
              text: text,
              isMe: isMe,
              timestamp: DateTime.fromMillisecondsSinceEpoch(parsedUser.timestamp),
              replyToId: parsedUser.replyToId,
              readMe: parsedUser.flagMe,
              readAny: parsedUser.flagAny,
              views: parsedUser.views,
              edited: parsedUser.edited,
            );
            _historyMessages.add(message);
          }).catchError((e) {
            print('[UI] Ошибка расшифровки: $e');
          });
        } catch (e) {
          print('[UI] Ошибка расшифровки: $e');
        }
      }
    } catch (e) {
      print('[UI] Ошибка обработки входящего сообщения: $e');
    }
  }

  void _showServerDialog() {
    final controller = TextEditingController(text: _serverAddress);
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Адрес сервера'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(hintText: 'например, vartchat.alwaysdata.net'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена'),
          ),
          ElevatedButton(
            onPressed: () {
              final newAddress = controller.text.trim();
              if (newAddress.isNotEmpty) {
                if (newAddress != _serverAddress) {
                  StorageService.clearAll();
                }
                setState(() {
                  _serverAddress = newAddress;
                  _errorMessage = null;
                });
                _wsService.disconnect();
                _subscription?.cancel();
                _subscription = null;
                _authSuccess = false;
                _historyMessages.clear();
                Navigator.pop(context);
              }
            },
            child: const Text('Сохранить'),
          ),
        ],
      ),
    );
  }

  Future<void> _onLoginPressed() async {
    if (!_isAgreed) return;
    await _connectAndAuth();
  }

  Widget _buildAgreementCheckbox() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Checkbox(
            value: _isAgreed,
            onChanged: (val) {
              setState(() => _isAgreed = val ?? false);
            },
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 14.0),
              child: RichText(
                text: TextSpan(
                  style: const TextStyle(fontSize: 12, height: 1.4),
                  children: [
                    const TextSpan(text: 'Я даю согласие на '),
                    TextSpan(
                      text: 'обработку персональных данных',
                      style: const TextStyle(color: Colors.blue, decoration: TextDecoration.underline),
                      recognizer: TapGestureRecognizer()
                        ..onTap = () => launchUrl(Uri.parse('https://vartrusdata.alwaysdata.net/coglpersdanvartchat.html'), mode: LaunchMode.externalApplication),
                    ),
                    const TextSpan(text: ', а также я прочитал(а) '),
                    TextSpan(
                      text: 'политику конфиденциальности',
                      style: const TextStyle(color: Colors.blue, decoration: TextDecoration.underline),
                      recognizer: TapGestureRecognizer()
                        ..onTap = () => launchUrl(Uri.parse('https://vartrusdata.alwaysdata.net/pkvartchat.html?v=2'), mode: LaunchMode.externalApplication),
                    ),
                    const TextSpan(text: ' и '),
                    TextSpan(
                      text: 'условия пользования',
                      style: const TextStyle(color: Colors.blue, decoration: TextDecoration.underline),
                      recognizer: TapGestureRecognizer()
                        ..onTap = () => launchUrl(Uri.parse('https://vartrusdata.alwaysdata.net/ypvartchat.html?v=2'), mode: LaunchMode.externalApplication),
                    ),
                    const TextSpan(text: ' и согласен(сна) с ними.'),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('VartChat'),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings),
            onPressed: _showServerDialog,
            tooltip: 'Сменить сервер',
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24.0),
        child: AutofillGroup(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(height: 20),
              Text('VartChat', style: Theme.of(context).textTheme.headlineLarge),
              const SizedBox(height: 32),
              if (_errorMessage != null) ...[
                Text(_errorMessage!, style: const TextStyle(color: Colors.red), textAlign: TextAlign.center),
                const SizedBox(height: 16),
              ],
              TextField(
                controller: _phoneController,
                decoration: const InputDecoration(labelText: 'Телефон'),
                keyboardType: TextInputType.phone,
                autofillHints: const [AutofillHints.telephoneNumber],
              ),
              const SizedBox(height: 16),
              if (_isRegister) ...[
                const SizedBox(height: 8),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Данные для входа',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _passwordController,
                  decoration: const InputDecoration(
                    labelText: 'Пароль',
                    helperText: 'Минимум 6 символов',
                  ),
                  obscureText: true,
                  autofillHints: const [AutofillHints.newPassword],
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _passwordRepeatController,
                  decoration: const InputDecoration(labelText: 'Повторить пароль'),
                  obscureText: true,
                  autofillHints: const [AutofillHints.newPassword],
                ),
                const SizedBox(height: 24),
                const Divider(),
                const SizedBox(height: 8),
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Профиль',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _usernameController,
                  onChanged: _scheduleUsernameCheck,
                  decoration: InputDecoration(
                    labelText: 'Username',
                    helperText: _usernameStatusText ?? 'Без @, только латиница, цифры и _',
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
              ] else ...[
                const SizedBox(height: 16),
                TextField(
                  controller: _passwordController,
                  decoration: const InputDecoration(labelText: 'Пароль'),
                  obscureText: true,
                  autofillHints: const [AutofillHints.password],
                ),
              ],
              const SizedBox(height: 24),
              _buildAgreementCheckbox(),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: (!_isAgreed || _isLoading || (_isRegister && _usernameStatus == 'taken'))
                    ? null
                    : _onLoginPressed,
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 50),
                ),
                child: _isLoading
                    ? const CircularProgressIndicator()
                    : Text(_isRegister ? 'Зарегистрироваться' : 'Войти'),
              ),
              TextButton(
                onPressed: () => setState(() => _isRegister = !_isRegister),
                child: Text(_isRegister ? 'Уже есть аккаунт?' : 'Нет аккаунта?'),
              ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _wsService.isConnected ? Colors.green : Colors.red,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _wsService.isConnected ? 'Подключено' : 'Не подключено',
                    style: const TextStyle(fontSize: 12),
                  ),
                  const SizedBox(width: 16),
                  Text(
                    'Сервер: $_serverAddress',
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                ],
              ),
              const SizedBox(height: 20),
            ],
          ),
        ),
      ),
    );
  }
}