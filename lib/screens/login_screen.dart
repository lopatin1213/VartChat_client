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
import 'register_identity_screen.dart';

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

  Timer? _phoneDebounce;
  String? _phoneStatus; // null | 'checking' | 'free' | 'taken' | 'error'
  String? _phoneStatusText;
  Completer<String>? _pendingCheck;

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
    _phoneDebounce?.cancel();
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

  /// Планирует проверку телефона через 3 секунды после последнего ввода.
  /// Повторный вызов сбрасывает таймер, поэтому запрос уходит только после паузы.
  void _schedulePhoneCheck(String value) {
    _phoneDebounce?.cancel();
    final candidate = value.trim();
    if (candidate.isEmpty || !_phonePattern.hasMatch(candidate)) {
      if (mounted) {
        setState(() {
          _phoneStatus = null;
          _phoneStatusText = null;
        });
      }
      return;
    }
    _phoneDebounce = Timer(const Duration(seconds: 3), () {
      _runPhoneCheck(candidate);
    });
  }

  Future<void> _runPhoneCheck(String phone) async {
    if (!mounted) return;
    setState(() {
      _phoneStatus = 'checking';
      _phoneStatusText = 'Проверяю...';
    });
    final verdict = await _sendRegisterCheck(phone, null);
    if (!mounted) return;
    setState(() {
      switch (verdict) {
        case 'free':
          _phoneStatus = 'free';
          _phoneStatusText = 'Телефон свободен';
        case 'taken':
          _phoneStatus = 'taken';
          _phoneStatusText = 'Этот телефон уже зарегистрирован';
        default:
          _phoneStatus = 'error';
          _phoneStatusText = 'Не удалось проверить';
      }
    });
  }

  /// Подключается к серверу без авторизации: register_check доступен
  /// сразу после handshake, до входа в аккаунт.
  Future<bool> _ensureConnected() async {
    if (_wsService.isConnected && _wsService.sessionKey != null) return true;
    try {
      await _wsService.connect(_serverAddress);
      final hsErr = await _wsService.performHandshake();
      if (hsErr != null) {
        await _wsService.disconnect();
        return false;
      }
      _subscription?.cancel();
      _subscription = _wsService.onMessage.listen(_handleIncomingMessage);
      await StorageService.saveServer(_serverAddress);
      return true;
    } catch (e) {
      debugPrint('[UI] connect error: $e');
      return false;
    }
  }

  /// Отправляет 0x04 с командой register_check и ждёт ответ сервера.
  /// Возвращает 'free', 'taken', 'invalid' или 'error'.
  Future<String> _sendRegisterCheck(String phone, String? username) async {
    if (!await _ensureConnected()) return 'error';
    if (_pendingCheck != null) return 'error';

    final completer = Completer<String>();
    _pendingCheck = completer;
    try {
      final payload = username == null
          ? 'register_check|$phone|'
          : 'register_check|$phone|$username';
      await _wsService.sendAuthRaw(payload);
      return await completer.future.timeout(
        const Duration(seconds: 8),
        onTimeout: () => 'error',
      );
    } catch (e) {
      debugPrint('[UI] register_check error: $e');
      return 'error';
    } finally {
      if (identical(_pendingCheck, completer)) _pendingCheck = null;
    }
  }
  /// Возвращает текст ошибки или null, если данные корректны.
  /// Проверяется только регистрация: телефон в международном формате
  /// (начинается с +), username без '@' и спецсимволов, совпадение паролей.
  static final _phonePattern = RegExp(r'^\+\d{7,15}$');

  Future<void> _connectAndAuth({String? restoreToken}) async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      if (!_wsService.isConnected || _wsService.sessionKey == null) {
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

        if (text.startsWith('reject|') || text.startsWith('valid|')) {
          final parts = text.split('|');
          final verdict = parts.length > 1 ? parts[1].trim() : '';
          final pending = _pendingCheck;
          if (pending != null && !pending.isCompleted) {
            pending.complete(
              text.startsWith('valid|')
                  ? 'free'
                  : switch (verdict) {
                      'username' => 'taken',
                      'invalid' => 'invalid',
                      'phone' => 'taken',
                      _ => 'error',
                    },
            );
            return;
          }
          if (mounted) {
            setState(() {
              if (text.startsWith('valid|')) {
                _phoneStatus = 'free';
                _phoneStatusText = 'Телефон свободен';
              } else if (verdict == 'phone') {
                _phoneStatus = 'taken';
                _phoneStatusText = 'Этот телефон уже зарегистрирован';
              } else if (verdict == 'username') {
                _phoneStatus = 'taken';
                _phoneStatusText = 'Username уже занят';
              } else if (verdict == 'invalid') {
                _phoneStatus = 'invalid';
                _phoneStatusText =
                    'Username: 3–32 символа, только латиница, цифры и _';
              } else {
                _phoneStatus = 'error';
                _phoneStatusText = 'Не удалось проверить';
              }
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

    if (!_isRegister) {
      await _connectAndAuth();
      return;
    }

    final phone = _phoneController.text.trim();
    final password = _passwordController.text.trim();
    if (phone.isEmpty || password.isEmpty) {
      setState(() => _errorMessage = 'Телефон и пароль обязательны');
      return;
    }

    final stepOneError = _validateCredentials(phone, password);
    if (stepOneError != null) {
      setState(() => _errorMessage = stepOneError);
      return;
    }

    final identity = await Navigator.push<IdentityData>(
      context,
      MaterialPageRoute(
        builder: (_) => RegisterIdentityScreen(
          phone: phone,
          checkUsername: (name) => _sendRegisterCheck(phone, name),
        ),
      ),
    );
    if (identity == null || !mounted) return;

    _usernameController.text = identity.username;
    _firstNameController.text = identity.firstName;
    _lastNameController.text = identity.lastName;

    await _connectAndAuth();
  }

  /// Первый шаг регистрации: только телефон и пароль.
  String? _validateCredentials(String phone, String password) {
    if (!_phonePattern.hasMatch(phone)) {
      return 'Телефон должен быть в формате +7XXXXXXXXXX (с плюсом и только цифрами)';
    }
    final repeat = _passwordRepeatController.text.trim();
    if (repeat.isEmpty) {
      return 'Повторите пароль';
    }
    if (repeat != password) {
      return 'Пароли не совпадают';
    }
    return null;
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
                onChanged: _isRegister ? _schedulePhoneCheck : null,
                decoration: InputDecoration(
                  labelText: 'Телефон',
                  helperText: _phoneStatusText,
                  helperStyle: TextStyle(
                    color: switch (_phoneStatus) {
                      'taken' || 'error' => Colors.red,
                      'free' => Colors.green,
                      _ => null,
                    },
                  ),
                ),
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
                onPressed: (!_isAgreed || _isLoading || (_isRegister && _phoneStatus == 'taken'))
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
