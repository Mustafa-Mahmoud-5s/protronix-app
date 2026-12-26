import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

enum Mode { auto, wifi, ble }

class LogEntry {
  LogEntry(this.text, this.source) : time = DateTime.now();
  final DateTime time;
  final String text, source;
}

class _Pending {
  _Pending(this.id, this.on);
  final int id;
  final bool on;
  int tries = 0;
  Timer? timer;
}

const _svc = '7a1e0001-5b2c-4c8e-9f3a-2d6b8c1e4f10';
const _cmd = '7a1e0002-5b2c-4c8e-9f3a-2d6b8c1e4f10';
const _state = '7a1e0003-5b2c-4c8e-9f3a-2d6b8c1e4f10';

class RelayController extends ChangeNotifier {
  Mode mode = Mode.auto;
  String host = '192.168.4.1', key = 'change-me-123';
  String ip = '-', mac = '-';
  String? error;
  int count = 8, mask = 0, wifiRssi = 0, bleRssi = 0;
  final names = List.generate(8, (i) => 'Channel ${i + 1}');
  final icons = List.filled(8, 0);
  final log = <LogEntry>[];
  final _pending = <int, _Pending>{};

  late SharedPreferences _prefs;
  WebSocketChannel? _ws;
  bool _wsUp = false, _restUp = false, _busyW = false, _busyB = false, _synced = false;
  DateTime _wsSeen = DateTime.now();
  BluetoothDevice? _dev;
  BluetoothCharacteristic? _tx;
  final _bleSubs = <StreamSubscription>[];
  int _id = Random().nextInt(1 << 30) + 1;

  bool get wifiUp => mode != Mode.ble && (_wsUp || _restUp);
  bool get bleUp => mode != Mode.wifi && _tx != null;
  bool get online => wifiUp || bleUp;
  String get transport => wifiUp ? 'Wi-Fi' : bleUp ? 'BLE' : 'Offline';
  bool isOn(int i) => _pending[i]?.on ?? (mask & (1 << i)) != 0;
  bool isPending(int i) => _pending.containsKey(i);

  Future<void> start() async {
    _prefs = await SharedPreferences.getInstance();
    host = _prefs.getString('host') ?? host;
    key = _prefs.getString('key') ?? key;
    for (var i = 0; i < 8; i++) {
      names[i] = _prefs.getString('name$i') ?? names[i];
      icons[i] = _prefs.getInt('icon$i') ?? 0;
    }
    Timer.periodic(const Duration(seconds: 3), (_) => _tick());
    _tick();
  }

  void _tick() {
    if (mode != Mode.ble) _serviceWifi();
    if (mode != Mode.wifi) _serviceBle();
    notifyListeners();
  }

  // ---- Wi-Fi: WebSocket first, REST fallback ----
  Future<void> _serviceWifi() async {
    if (_busyW) return;
    _busyW = true;
    try {
      if (_ws != null) {
        if (DateTime.now().difference(_wsSeen).inSeconds > 8) {
          _dropWs();
        } else {
          _ws!.sink.add(_msg({'cmd': 'get'}));
          return;
        }
      }
      try {
        final ch = WebSocketChannel.connect(Uri.parse('ws://$host:81'));
        await ch.ready.timeout(const Duration(seconds: 3));
        _ws = ch;
        _wsSeen = DateTime.now();
        ch.stream.listen((d) {
          _wsUp = true;
          _wsSeen = DateTime.now();
          _onState(d as String, true);
        }, onDone: () {
          if (_ws == ch) _dropWs();
        }, onError: (_) {
          if (_ws == ch) _dropWs();
        });
        ch.sink.add(_msg({'cmd': 'get'}));
      } catch (_) {
        try {
          final r = await http
              .get(Uri.http(host, '/api/state', {'key': key}))
              .timeout(const Duration(seconds: 2));
          _restUp = r.statusCode == 200;
          if (_restUp) _onState(r.body, true);
        } catch (_) {
          _restUp = false;
        }
      }
    } finally {
      _busyW = false;
    }
  }

  void _dropWs() {
    _ws?.sink.close();
    _ws = null;
    _wsUp = false;
    notifyListeners();
  }

  // ---- BLE ----
  Future<void> _serviceBle() async {
    if (_busyB) return;
    _busyB = true;
    var step = 'read';
    try {
      if (_tx != null) {
        bleRssi = await _dev!.readRssi();
        await _bleSend(_msg({'cmd': 'get'}));
        return;
      }
      step = 'Bluetooth is off';
      await FlutterBluePlus.adapterState
          .firstWhere((s) => s == BluetoothAdapterState.on)
          .timeout(const Duration(seconds: 2));
      // A device the phone is already connected to does not advertise.
      step = 'permission';
      final known = await FlutterBluePlus.systemDevices([Guid(_svc)]);
      final BluetoothDevice dev;
      if (known.isNotEmpty) {
        dev = known.first;
      } else {
        step = 'scan (device not found)';
        await FlutterBluePlus.startScan(
            timeout: const Duration(seconds: 6), androidUsesFineLocation: true);
        final found = await FlutterBluePlus.onScanResults
            .map((list) => list
                .where((r) =>
                    r.advertisementData.serviceUuids.contains(Guid(_svc)) ||
                    r.advertisementData.advName == 'ProtronixRelay')
                .toList())
            .firstWhere((list) => list.isNotEmpty)
            .timeout(const Duration(seconds: 7));
        await FlutterBluePlus.stopScan();
        dev = found.first.device;
      }
      _dev = dev;
      step = 'connect';
      await dev.connect(timeout: const Duration(seconds: 8));
      final service = (await dev.discoverServices())
          .firstWhere((s) => s.uuid == Guid(_svc));
      final state = service.characteristics.firstWhere((c) => c.uuid == Guid(_state));
      _bleSubs.add(state.onValueReceived
          .listen((v) => _onState(utf8.decode(v, allowMalformed: true), false)));
      await state.setNotifyValue(true);
      _bleSubs.add(dev.connectionState.listen((s) {
        if (s == BluetoothConnectionState.disconnected) _dropBle();
      }));
      _tx = service.characteristics.firstWhere((c) => c.uuid == Guid(_cmd));
      if (error?.startsWith('BLE') ?? false) error = null;
      await _bleSend(_msg({'cmd': 'get'}));
    } catch (e) {
      await _dropBle();
      error = 'BLE failed at $step: $e';
      notifyListeners();
    } finally {
      _busyB = false;
    }
  }

  Future<void> _dropBle() async {
    _tx = null;
    for (final s in _bleSubs) {
      s.cancel();
    }
    _bleSubs.clear();
    final d = _dev;
    _dev = null;
    try {
      await d?.disconnect();
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _bleSend(String s) async {
    try {
      await _tx?.write(utf8.encode(s));
    } catch (_) {
      await _dropBle();
    }
  }

  // ---- State and commands ----
  String _msg(Map<String, Object> m) => jsonEncode({...m, 'key': key});

  void _onState(String raw, bool viaWifi) {
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final next = j['m'] as int;
      count = j['n'] as int;
      if (_synced) {
        for (var i = 0; i < count; i++) {
          if (((next ^ mask) & (1 << i)) != 0) {
            _addLog('${names[i]} ${(next & (1 << i)) != 0 ? 'on' : 'off'}', j['src'] as String);
          }
        }
      }
      _synced = true;
      mask = next;
      ip = j['ip'] as String;
      mac = j['mac'] as String;
      wifiRssi = j['rssi'] as int;
      _pending.removeWhere((_, p) {
        if (p.id != j['ack']) return false;
        p.timer?.cancel();
        return true;
      });
      notifyListeners();
    } catch (_) {/* ignore malformed frames */}
  }

  void _addLog(String text, String source) {
    log.insert(0, LogEntry(text, source));
    if (log.length > 100) log.removeLast();
  }

  void setRelay(int i, bool on) {
    if (!online) return;
    error = null;
    _pending[i]?.timer?.cancel();
    final p = _Pending(_id++, on);
    _pending[i] = p;
    _send(i, p);
    notifyListeners();
  }

  void setAll(bool on) {
    for (var i = 0; i < count; i++) {
      setRelay(i, on);
    }
  }

  Future<void> _send(int i, _Pending p) async {
    if (_pending[i] != p) return;
    if (p.tries++ >= 3 || !online) {
      _pending.remove(i); // roll back the optimistic value
      error = 'No reply for ${names[i]}. Check the connection and try again.';
      notifyListeners();
      return;
    }
    p.timer = Timer(const Duration(milliseconds: 3500), () => _send(i, p));
    final m = _msg({'cmd': 'set', 'ch': i + 1, 'on': p.on, 'id': p.id});
    // A retry skips a Wi-Fi link that just failed to answer, if BLE is up.
    if (wifiUp && (p.tries == 1 || !bleUp)) {
      if (_wsUp) {
        _ws!.sink.add(m);
      } else {
        try {
          final r = await http
              .post(Uri.http(host, '/api/cmd'), body: m)
              .timeout(const Duration(seconds: 3));
          if (r.statusCode == 200) _onState(r.body, true);
        } catch (_) {
          _restUp = false;
        }
      }
    } else {
      await _bleSend(m);
    }
  }

  // ---- Settings ----
  Future<void> setMode(Mode m) async {
    mode = m;
    if (m == Mode.ble) {
      _dropWs();
      _restUp = false;
    }
    if (m == Mode.wifi) await _dropBle();
    _tick();
  }

  void saveConnection(String h, String k) {
    host = h.trim();
    key = k;
    _prefs.setString('host', host);
    _prefs.setString('key', key);
    _dropWs();
    _restUp = false;
    _tick();
  }

  void customize(int i, String name, int icon) {
    names[i] = name.trim().isEmpty ? 'Channel ${i + 1}' : name.trim();
    icons[i] = icon;
    _prefs.setString('name$i', names[i]);
    _prefs.setInt('icon$i', icon);
    notifyListeners();
  }
}
