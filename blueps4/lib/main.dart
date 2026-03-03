import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gamepads/gamepads.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

void main() {
  runApp(const PS4BridgeApp());
}

class PS4BridgeApp extends StatelessWidget {
  const PS4BridgeApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PS4 Bridge',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF00439C),
          secondary: Color(0xFF0070CC),
        ),
        scaffoldBackgroundColor: const Color(0xFF0A0A1A),
      ),
      home: const BridgePage(),
    );
  }
}

class BridgePage extends StatefulWidget {
  const BridgePage({super.key});

  @override
  State<BridgePage> createState() => _BridgePageState();
}

class _BridgePageState extends State<BridgePage> {
  // USB siempre apunta a localhost gracias a ADB forward
  static const String _serverUrl = 'ws://127.0.0.1:3000';
  static const double _axisDeadzone = 0.15;

  WebSocketChannel? _channel;
  StreamSubscription<GamepadEvent>? _gamepadSubscription;
  final FocusNode _controllerFocusNode = FocusNode();
  final Set<LogicalKeyboardKey> _pressedKeys = <LogicalKeyboardKey>{};
  final Map<String, double> _gamepadButtons = <String, double>{};
  final Map<String, double> _gamepadAxes = <String, double>{};

  bool _connected = false;
  bool _wsConnected = false;

  String _status =
      'Conectá el cable USB y corré:\nadb forward tcp:3000 tcp:3000';
  String _lastInput = '{}';

  // --- Conectar WebSocket por USB (ADB forward) ---
  void _connectWebSocket() {
    try {
      _channel = WebSocketChannel.connect(Uri.parse(_serverUrl));

      setState(() {
        _wsConnected = true;
        _status = _connected
            ? '✓ Todo conectado — enviando datos'
            : '✓ PC conectada por USB — falta el control';
      });

      _channel!.stream.listen(
        (message) => debugPrint('Servidor: $message'),
        onError: (e) {
          setState(() {
            _wsConnected = false;
            _status = 'Error USB: $e\nVerificá que adb forward esté activo';
          });
        },
        onDone: () {
          setState(() {
            _wsConnected = false;
            _status = 'PC desconectada';
          });
        },
      );
    } catch (e) {
      setState(
        () =>
            _status = 'No se pudo conectar.\nVerificá el cable y adb forward.',
      );
    }
  }

  bool _isPressed(LogicalKeyboardKey key) => _pressedKeys.contains(key);

  String _keyName(LogicalKeyboardKey key) {
    final debug = key.debugName ?? '';
    return '$debug ${key.keyLabel}'.toLowerCase();
  }

  bool _nameHas(LogicalKeyboardKey key, List<String> needles) {
    final keyName = _keyName(key);
    return needles.any((n) => keyName.contains(n));
  }

  bool _isAnyPressedByName(List<String> needles) {
    return _pressedKeys.any((key) => _nameHas(key, needles));
  }

  String _normalizeGamepadKey(String key) {
    return key.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), ' ').trim();
  }

  bool _gamepadKeyHas(String key, List<String> needles) {
    final normalized = _normalizeGamepadKey(key);
    return needles.any(
      (needle) => normalized.contains(_normalizeGamepadKey(needle)),
    );
  }

  bool _isGamepadButtonPressedValue(String key, double value) {
    if (key.toUpperCase().startsWith('KEYCODE_')) {
      return value == 0;
    }
    return value > 0.5;
  }

  bool _isAnyGamepadButtonPressed(List<String> needles) {
    for (final entry in _gamepadButtons.entries) {
      if (_gamepadKeyHas(entry.key, needles) &&
          _isGamepadButtonPressedValue(entry.key, entry.value)) {
        return true;
      }
    }
    return false;
  }

  double _getGamepadAxisValue(List<String> needles) {
    for (final entry in _gamepadAxes.entries) {
      if (_gamepadKeyHas(entry.key, needles)) {
        return entry.value;
      }
    }
    return 0;
  }

  double _normalizeStickAxis(double value) {
    if (value.abs() < _axisDeadzone) return 0;
    return value.clamp(-1.0, 1.0);
  }

  int _axisToByte(double value) {
    final normalized = ((_normalizeStickAxis(value) + 1) / 2).clamp(0.0, 1.0);
    return (normalized * 255).round();
  }

  int _triggerToByte(double value) {
    final normalized = value < 0 ? ((value + 1) / 2) : value;
    return (normalized.clamp(0.0, 1.0) * 255).round();
  }

  bool _buttonOrGamepadPressed(
    LogicalKeyboardKey keyboardKey,
    List<String> aliases,
  ) {
    return _isPressed(keyboardKey) || _isAnyGamepadButtonPressed(aliases);
  }

  Future<void> _startGamepadListener() async {
    await _gamepadSubscription?.cancel();

    _gamepadSubscription = Gamepads.events.listen(
      _onGamepadEvent,
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          _status = 'Error leyendo gamepad: $error';
        });
      },
    );
  }

  void _onGamepadEvent(GamepadEvent event) {
    if (event.type == KeyType.button) {
      _gamepadButtons[event.key] = event.value;
    } else {
      _gamepadAxes[event.key] = event.value;
    }

    if (!_connected) {
      setState(() {
        _connected = true;
        _status = _wsConnected
            ? '✓ Todo conectado — enviando datos'
            : '✓ Control detectado — falta conectar la PC';
      });
    }

    _emitControllerData();
  }

  bool _isDpadUp() =>
      _isPressed(LogicalKeyboardKey.arrowUp) ||
      _isAnyPressedByName(const ['dpad up', 'd-pad up', 'hat up']) ||
      _isAnyGamepadButtonPressed(const ['dpad up', 'keycode dpad up', 'button 12']) ||
      _getGamepadAxisValue(const ['axis hat y', 'dpad y axis']) > 0.5;

  bool _isDpadRight() =>
      _isPressed(LogicalKeyboardKey.arrowRight) ||
      _isAnyPressedByName(const ['dpad right', 'd-pad right', 'hat right']) ||
      _isAnyGamepadButtonPressed(const ['dpad right', 'keycode dpad right', 'button 15']) ||
      _getGamepadAxisValue(const ['axis hat x', 'dpad x axis']) > 0.5;

  bool _isDpadDown() =>
      _isPressed(LogicalKeyboardKey.arrowDown) ||
      _isAnyPressedByName(const ['dpad down', 'd-pad down', 'hat down']) ||
      _isAnyGamepadButtonPressed(const ['dpad down', 'keycode dpad down', 'button 13']) ||
      _getGamepadAxisValue(const ['axis hat y', 'dpad y axis']) < -0.5;

  bool _isDpadLeft() =>
      _isPressed(LogicalKeyboardKey.arrowLeft) ||
      _isAnyPressedByName(const ['dpad left', 'd-pad left', 'hat left']) ||
      _isAnyGamepadButtonPressed(const ['dpad left', 'keycode dpad left', 'button 14']) ||
      _getGamepadAxisValue(const ['axis hat x', 'dpad x axis']) < -0.5;

  bool _isControllerKey(LogicalKeyboardKey key) {
    final knownKeys = <LogicalKeyboardKey>{
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.gameButtonA,
      LogicalKeyboardKey.gameButtonB,
      LogicalKeyboardKey.gameButtonX,
      LogicalKeyboardKey.gameButtonY,
      LogicalKeyboardKey.gameButtonStart,
      LogicalKeyboardKey.gameButtonSelect,
    };

    if (knownKeys.contains(key)) return true;

    return _nameHas(key, const [
      'dpad',
      'd-pad',
      'hat',
      'l1',
      'r1',
      'l2',
      'r2',
      'thumb',
      'stick',
      'button 4',
      'button 5',
      'button 6',
      'button 7',
      'button 8',
      'button 9',
      'button 10',
      'button 11',
    ]);
  }

  void _onControllerKeyEvent(KeyEvent event) {
    final key = event.logicalKey;
    if (!_isControllerKey(key)) return;

    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      _pressedKeys.add(key);
    } else if (event is KeyUpEvent) {
      _pressedKeys.remove(key);
    }

    if (!_connected) {
      setState(() {
        _connected = true;
        _status = _wsConnected
            ? '✓ Todo conectado — enviando datos'
            : '✓ Control detectado — falta conectar la PC';
      });
    }

    _emitControllerData();
  }

  void _emitControllerData() {
    final lxAxis = _getGamepadAxisValue(
      const ['axis x', 'analog 0', 'leftstick xaxis', 'left stick x'],
    );
    final lyAxis = _getGamepadAxisValue(
      const ['axis y', 'analog 1', 'leftstick yaxis', 'left stick y'],
    );
    final rxAxis = _getGamepadAxisValue(
      const ['axis z', 'analog 2', 'rightstick xaxis', 'right stick x'],
    );
    final ryAxis = _getGamepadAxisValue(
      const ['axis rz', 'analog 3', 'rightstick yaxis', 'right stick y'],
    );

    final l2Button = _isAnyGamepadButtonPressed(
      const ['keycode button l2', 'left trigger', 'button 6'],
    );
    final r2Button = _isAnyGamepadButtonPressed(
      const ['keycode button r2', 'right trigger', 'button 7'],
    );

    final l2Axis = math.max(
      _getGamepadAxisValue(const ['axis ltrigger', 'axis brake', 'left trigger']),
      _getGamepadAxisValue(const ['analog 6']),
    );
    final r2Axis = math.max(
      _getGamepadAxisValue(const ['axis rtrigger', 'axis gas', 'right trigger']),
      _getGamepadAxisValue(const ['analog 7']),
    );

    final input = {
      'lx': _axisToByte(lxAxis),
      'ly': _axisToByte(lyAxis),
      'rx': _axisToByte(rxAxis),
      'ry': _axisToByte(ryAxis),
      'dpad_up': _isDpadUp() ? 1 : 0,
      'dpad_right': _isDpadRight() ? 1 : 0,
      'dpad_down': _isDpadDown() ? 1 : 0,
      'dpad_left': _isDpadLeft() ? 1 : 0,
      'square': _buttonOrGamepadPressed(
        LogicalKeyboardKey.gameButtonX,
        const ['keycode button x', 'button 2', 'square'],
      )
          ? 1
          : 0,
      'cross': _buttonOrGamepadPressed(
        LogicalKeyboardKey.gameButtonA,
        const ['keycode button a', 'button 0', 'cross'],
      )
          ? 1
          : 0,
      'circle': _buttonOrGamepadPressed(
        LogicalKeyboardKey.gameButtonB,
        const ['keycode button b', 'button 1', 'circle'],
      )
          ? 1
          : 0,
      'triangle': _buttonOrGamepadPressed(
        LogicalKeyboardKey.gameButtonY,
        const ['keycode button y', 'button 3', 'triangle'],
      )
          ? 1
          : 0,
      'l1': (_isAnyPressedByName(const ['l1', 'left shoulder', 'button 4']) ||
              _isAnyGamepadButtonPressed(
                const ['keycode button l1', 'left shoulder', 'button 4'],
              ))
          ? 1
          : 0,
      'r1': (_isAnyPressedByName(const ['r1', 'right shoulder', 'button 5']) ||
              _isAnyGamepadButtonPressed(
                const ['keycode button r1', 'right shoulder', 'button 5'],
              ))
          ? 1
          : 0,
      'l3': (_isAnyPressedByName(const ['l3', 'left thumb', 'button 10']) ||
              _isAnyGamepadButtonPressed(
                const ['keycode button thumbl', 'left thumb', 'button 10'],
              ))
          ? 1
          : 0,
      'r3': (_isAnyPressedByName(const ['r3', 'right thumb', 'button 11']) ||
              _isAnyGamepadButtonPressed(
                const ['keycode button thumbr', 'right thumb', 'button 11'],
              ))
          ? 1
          : 0,
      'share': (_isPressed(LogicalKeyboardKey.gameButtonSelect) ||
              _isAnyGamepadButtonPressed(
                const ['keycode button select', 'button 8', 'share'],
              ))
          ? 1
          : 0,
      'options': (_isPressed(LogicalKeyboardKey.gameButtonStart) ||
              _isAnyGamepadButtonPressed(
                const ['keycode button start', 'button 9', 'options'],
              ))
          ? 1
          : 0,
      'l2': l2Button ? 255 : _triggerToByte(l2Axis),
      'r2': r2Button ? 255 : _triggerToByte(r2Axis),
    };

    final jsonData = jsonEncode(input);
    setState(() => _lastInput = jsonData);

    if (_wsConnected) {
      _channel?.sink.add(jsonData);
    }
  }

  Future<void> _activateControllerCapture() async {
    await _startGamepadListener();
    _controllerFocusNode.requestFocus();

    final controllers = await Gamepads.list();
    final count = controllers.length;

    if (!mounted) return;

    setState(() {
      _status = _wsConnected
          ? '✓ PC conectada — gamepads: $count. Probá L1/L2/R1/R2.'
          : 'Lectura activa — gamepads: $count. Probá L1/L2/R1/R2.';
    });
  }

  void _disconnectAll({bool updateUi = true}) {
    _channel?.sink.close();
    _gamepadSubscription?.cancel();
    _gamepadSubscription = null;
    _pressedKeys.clear();
    _gamepadButtons.clear();
    _gamepadAxes.clear();
    if (!updateUi || !mounted) {
      _connected = false;
      _wsConnected = false;
      _status = 'Desconectado';
      _lastInput = '{}';
      return;
    }

    setState(() {
      _connected = false;
      _wsConnected = false;
      _status = 'Desconectado';
      _lastInput = '{}';
    });
  }

  @override
  void dispose() {
    _controllerFocusNode.dispose();
    _disconnectAll(updateUi: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: KeyboardListener(
        focusNode: _controllerFocusNode,
        autofocus: true,
        onKeyEvent: _onControllerKeyEvent,
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: 10),

                // Header
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFF00439C),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(
                        Icons.sports_esports,
                        color: Colors.white,
                        size: 28,
                      ),
                    ),
                    const SizedBox(width: 12),
                    const Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'PS4 Bridge',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                            color: Colors.white,
                          ),
                        ),
                        Text(
                          'Control BT → USB → PC',
                          style: TextStyle(fontSize: 13, color: Colors.grey),
                        ),
                      ],
                    ),
                  ],
                ),

                const SizedBox(height: 24),

                // Status card
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF111130),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: _connected && _wsConnected
                          ? Colors.greenAccent
                          : Colors.grey.shade800,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _connected && _wsConnected
                            ? Icons.check_circle
                            : Icons.info_outline,
                        color: _connected && _wsConnected
                            ? Colors.greenAccent
                            : Colors.amber,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _status,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 24),

                // Sección 1: USB
                _sectionTitle('1. CONEXIÓN USB (ADB)'),
                const SizedBox(height: 8),

                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFF050510),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.grey.shade800),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Corré esto en la PC antes de conectar:',
                        style: TextStyle(color: Colors.grey, fontSize: 12),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF0A0A0A),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          'adb forward tcp:3000 tcp:3000',
                          style: TextStyle(
                            color: Colors.greenAccent,
                            fontFamily: 'monospace',
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 10),

                _actionButton(
                  _wsConnected ? 'Desconectar PC' : 'Conectar a PC por USB',
                  _wsConnected ? Colors.redAccent : const Color(0xFF0070CC),
                  _wsConnected ? _disconnectAll : _connectWebSocket,
                  icon: _wsConnected ? Icons.usb_off : Icons.usb,
                ),

                const SizedBox(height: 24),

                // Sección 2: Control
                _sectionTitle('2. CONTROL PS4 (ANDROID GAMEPAD)'),
                const SizedBox(height: 8),

                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: const Color(0xFF111130),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'Emparejá el mando como "Wireless Controller", tocá "Activar lectura" y presioná cualquier botón (D-Pad incluido).',
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                ),
                const SizedBox(height: 10),
                _actionButton(
                  'Activar lectura de mando',
                  const Color(0xFF00439C),
                  _activateControllerCapture,
                  icon: Icons.sports_esports,
                ),

                // Chips de estado
                const SizedBox(height: 24),
                Row(
                  children: [
                    _statusChip('USB', _wsConnected, Icons.usb),
                    const SizedBox(width: 10),
                    _statusChip('Control', _connected, Icons.sports_esports),
                    const SizedBox(width: 10),
                    _statusChip(
                      'Enviando',
                      _connected && _wsConnected,
                      Icons.send,
                    ),
                  ],
                ),

                // Últimos datos
                if (_connected) ...[
                  const SizedBox(height: 24),
                  _sectionTitle('ÚLTIMO PAQUETE ENVIADO'),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: const Color(0xFF050510),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.grey.shade800),
                    ),
                    child: Text(
                      _lastInput,
                      style: const TextStyle(
                        color: Colors.greenAccent,
                        fontSize: 11,
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ],

                const SizedBox(height: 30),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(String title) => Text(
    title,
    style: const TextStyle(
      color: Colors.white38,
      fontSize: 11,
      fontWeight: FontWeight.w700,
      letterSpacing: 1.5,
    ),
  );

  Widget _statusChip(String label, bool active, IconData icon) => Expanded(
    child: Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        color: active ? const Color(0xFF0A2A0A) : const Color(0xFF111130),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: active ? Colors.greenAccent : Colors.grey.shade800,
        ),
      ),
      child: Column(
        children: [
          Icon(
            icon,
            size: 18,
            color: active ? Colors.greenAccent : Colors.grey,
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: active ? Colors.greenAccent : Colors.grey,
            ),
          ),
        ],
      ),
    ),
  );

  Widget _actionButton(
    String label,
    Color color,
    VoidCallback? onTap, {
    bool loading = false,
    IconData? icon,
  }) => ElevatedButton.icon(
    onPressed: onTap,
    icon: loading
        ? const SizedBox(
            height: 18,
            width: 18,
            child: CircularProgressIndicator(
              color: Colors.white,
              strokeWidth: 2,
            ),
          )
        : Icon(icon ?? Icons.play_arrow, color: Colors.white, size: 18),
    label: Text(
      label,
      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
    ),
    style: ElevatedButton.styleFrom(
      backgroundColor: color,
      padding: const EdgeInsets.symmetric(vertical: 14),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
  );
}
