import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';

import 'account_page.dart';
import 'auth_storage.dart';
import 'history_page.dart';
import 'reading_storage.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  
  String _userName = 'Name';
  static const String _deviceName = 'DSD TECH';
  final Guid _serviceUuid = Guid('0000ffe0-0000-1000-8000-00805f9b34fb');
  final Guid _dataCharUuid = Guid('0000ffe1-0000-1000-8000-00805f9b34fb');
 
  bool _bluetoothConnected = false;
  bool _bluetoothBusy = false;
  bool _dataNotificationsEnabled = false;
  int? _spo2;
  int? _bpm;
  DateTime? _lastUpdated;

  BluetoothDevice? _device;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  StreamSubscription<List<int>>? _dataSub;

  String _textPacketBuffer = '';
  int _receivedPacketCount = 0;
  String _lastPayload = '--';
  int _notificationCount = 0;

  BluetoothCharacteristic? _dataChar;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _loadUserName();
    _loadLatestReading();
  }

  Future<void> _loadUserName() async {
    final account = await AuthStorage.getSavedAccount();
    if (!mounted) return;
    setState(() {
      _userName = account['name'] ?? 'Name';
    });
  }

  Future<void> _loadLatestReading() async {
    final reading = ReadingStorage.getLatest();
    if (!mounted || reading == null) return;

    setState(() {
      _spo2 = reading.spo2;
      _bpm = reading.heartRate;
      _lastUpdated = reading.timestamp;
    });
  }

// ===========================================================================
// HANDLER (replaces _handleBluetoothPlaceholder)
// ===========================================================================
  Future<void> _handleBluetooth() async {
    if (_bluetoothBusy) return; // ignore taps while connecting/disconnecting
    setState(() => _bluetoothBusy = true);
 
    try {
      if (_bluetoothConnected) {
        await _disconnectBluetooth();
        _showSnack('Disconnected from $_deviceName.');
      } else {
        await _connectBluetooth();
        _showSnack('Connected to $_deviceName.');
      }
    } catch (e) {
      await _disconnectBluetooth(); // clean up any half-open connection
      _showSnack('Bluetooth error: $e');
    } finally {
      if (mounted) setState(() => _bluetoothBusy = false);
    }
  }

// ===========================================================================
  // CONNECT: check adapter, scan, connect, find characteristic, read data
  // ===========================================================================
 
  Future<void> _connectBluetooth() async {
    // 0. Runtime permissions. Only Android needs permission_handler here:
    //    on iOS, flutter_blue_plus shows the system Bluetooth prompt itself,
    //    and permission_handler reports "denied" unless extra Podfile flags
    //    are set, which used to block connecting entirely.
    if (Platform.isAndroid) {
      final statuses = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.location, // needed for scanning on Android 11 and older
      ].request();
      for (final p in [Permission.bluetoothScan, Permission.bluetoothConnect]) {
        final status = statuses[p];
        if (status != null && (status.isDenied || status.isPermanentlyDenied)) {
          throw Exception('Bluetooth permission was denied. Allow "Nearby devices" in app settings.');
        }
      }
    }

    // 1. Make sure Bluetooth is on. On iOS the adapter first reports
    //    "unknown" for a moment, so wait for "on" instead of reading .first.
    if (Platform.isAndroid &&
        FlutterBluePlus.adapterStateNow != BluetoothAdapterState.on) {
      try {
        await FlutterBluePlus.turnOn();
      } catch (_) {}
    }
    try {
      await FlutterBluePlus.adapterState
          .where((s) => s == BluetoothAdapterState.on)
          .first
          .timeout(const Duration(seconds: 5));
    } on TimeoutException {
      throw Exception('Bluetooth is turned off or not allowed for this app.');
    }

    // 2. Scan for the HM-10. Match by name (DSD TECH / HMSoft) or by the
    //    advertised FFE0 serial service, so a renamed module is still found.
    final completer = Completer<BluetoothDevice>();
    final scanSub = FlutterBluePlus.onScanResults.listen((results) {
      for (final r in results) {
        if (completer.isCompleted) return;
        final names = [r.device.platformName, r.advertisementData.advName]
            .map((n) => n.trim().toUpperCase());
        final nameMatch = names.any((n) =>
            n == _deviceName.toUpperCase() || n.contains('DSD') || n.contains('HMSOFT'));
        final serviceMatch = r.advertisementData.serviceUuids
            .any((u) => _uuidEquals(u, _serviceUuid));
        if (nameMatch || serviceMatch) {
          debugPrint('BLE found ${r.device.remoteId} "${r.advertisementData.advName}"');
          completer.complete(r.device);
        }
      }
    });

    BluetoothDevice device;
    try {
      await FlutterBluePlus.startScan(timeout: const Duration(seconds: 10));
      device = await completer.future.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      throw Exception('Device not found. Make sure it is powered, in range, '
          'and not connected to another phone/app.');
    } finally {
      await scanSub.cancel();
      await FlutterBluePlus.stopScan();
    }

    // 3. Connect.
    await device.connect(
      license: License.nonprofit,
      timeout: const Duration(seconds: 15),
      autoConnect: false,
    );
    _device = device;

    // 4. Keep the UI in sync if the module drops the connection on its own.
    //    Skip the current-state replay so we only react to real changes.
    _connSub = device.connectionState.skip(1).listen((state) {
      debugPrint('BLE connection state: $state');
      if (state == BluetoothConnectionState.disconnected && mounted) {
        _dataSub?.cancel();
        _dataSub = null;
        _pollTimer?.cancel();
        _pollTimer = null;
        _dataChar = null;
        _textPacketBuffer = '';
        setState(() {
          _bluetoothConnected = false;
          _dataNotificationsEnabled = false;
        });
      }
    });

    // 5. Discover services and find the HM-10 data characteristic (FFE1).
    //    Compare UUIDs as normalized 128-bit strings: depending on platform
    //    the plugin may report "ffe1" or the full 128-bit form.
    final services = await device.discoverServices();
    BluetoothCharacteristic? dataChar;
    for (final service in services) {
      for (final c in service.characteristics) {
        debugPrint('BLE char ${service.uuid}/${c.uuid} props=${c.properties}');
        if (_uuidEquals(c.uuid, _dataCharUuid) &&
            (dataChar == null || _uuidEquals(service.uuid, _serviceUuid))) {
          dataChar = c;
        }
      }
    }
    if (dataChar == null) {
      throw Exception('HM-10 data characteristic (FFE1) not found on this device.');
    }
    _dataChar = dataChar;

    // 6. Subscribe to notifications. Listen first, then enable, so the
    //    first packet isn't missed.
    if (dataChar.properties.notify || dataChar.properties.indicate) {
      await _dataSub?.cancel();
      _dataSub = dataChar.onValueReceived.listen(_onNotificationReceived);
      device.cancelWhenDisconnected(_dataSub!);
      await dataChar.setNotifyValue(true);
      if (mounted) setState(() => _dataNotificationsEnabled = true);
    } else if (dataChar.properties.read) {
      // 7. Fallback: poll if the characteristic can't notify.
      _onReadReceived(await dataChar.read());
      _pollTimer = Timer.periodic(const Duration(seconds: 2), (timer) async {
        if (!_bluetoothConnected || _dataChar == null) {
          timer.cancel();
          return;
        }
        try {
          _onReadReceived(await _dataChar!.read());
        } catch (e) {
          debugPrint('Periodic read error: $e');
        }
      });
    } else {
      throw Exception('Characteristic is neither readable nor notifiable.');
    }

    _textPacketBuffer = '';
    if (mounted) setState(() => _bluetoothConnected = true);
  }

  static bool _uuidEquals(Guid a, Guid b) =>
      a.str128.toLowerCase() == b.str128.toLowerCase();

// ===========================================================================
  // DISCONNECT
  // ===========================================================================
 
  Future<void> _disconnectBluetooth() async {
    await _dataSub?.cancel();
    await _connSub?.cancel();
    _dataSub = null;
    _connSub = null;
 
    try {
      await _device?.disconnect();
    } catch (_) {}
    _device = null;
 
    _textPacketBuffer = '';
 
    if (mounted) {
      setState(() {
        _bluetoothConnected = false;
        _dataNotificationsEnabled = false;
      });
    }

    _pollTimer?.cancel();
    _pollTimer = null;
    _dataChar = null;
  }

void _onNotificationReceived(List<int> bytes) {
    _notificationCount++;
    _onDataReceived(bytes);
  }

  void _onReadReceived(List<int> bytes) {
    _onDataReceived(bytes);
  }

  void _onDataReceived(List<int> bytes) {
    if (!mounted || bytes.isEmpty) return;

    // Binary module output (non-text bytes): parse the packet directly.
    if (!ReadingStorage.isPrintable(bytes)) {
      final hexPayload = bytes
          .map((byte) => byte.toRadixString(16).padLeft(2, '0').toUpperCase())
          .join(' ');
      setState(() => _lastPayload = 'HEX: $hexPayload');
      final packet = ReadingStorage.parsePulsePacket(bytes);
      if (packet != null) _acceptPacket(packet.spo2, packet.heartRate);
      return;
    }

    // Text from the Arduino arrives split across ~20-byte BLE notifications,
    // so buffer until a full line (terminated by '\n') is available.
    _textPacketBuffer += String.fromCharCodes(bytes).replaceAll('\r', '');

    while (_textPacketBuffer.contains('\n')) {
      final newlineIndex = _textPacketBuffer.indexOf('\n');
      final line = _textPacketBuffer.substring(0, newlineIndex).trim();
      _textPacketBuffer = _textPacketBuffer.substring(newlineIndex + 1);
      if (line.isEmpty) continue;

      setState(() => _lastPayload = line);
      final linePacket = ReadingStorage.parsePulseLine(line);
      if (linePacket != null) {
        _acceptPacket(linePacket.spo2, linePacket.heartRate);
      }
    }

    // Guard against a missing newline growing the buffer forever.
    if (_textPacketBuffer.length > 512) {
      _textPacketBuffer = '';
    }
  }

  DateTime? _lastSavedAt;

  void _acceptPacket(int spo2, int heartRate) {
    if (!mounted) return;

    final now = DateTime.now();
    setState(() {
      _spo2 = spo2;
      _bpm = heartRate;
      _lastUpdated = now;
      _receivedPacketCount++;
    });

    // Persist at most one reading per second (the Arduino may send several
    // lines/sec) so history isn't flooded and the 1000-entry cap isn't hit
    // within minutes.
    if (_lastSavedAt != null &&
        now.difference(_lastSavedAt!) < const Duration(seconds: 1)) {
      return;
    }
    _lastSavedAt = now;

    unawaited(ReadingStorage.save(PulseReading(
      timestamp: now,
      spo2: spo2,
      heartRate: heartRate,
    )));
  }
 
  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  void dispose() {
    _dataSub?.cancel();
    _connSub?.cancel();
    _device?.disconnect();
    _pollTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final recentReadings = ReadingStorage.getAll().take(4).toList();
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: Text('Welcome, $_userName!'),
        titleTextStyle: const TextStyle(
          fontSize: 30,
          fontWeight: FontWeight.w700,
          color: Color(0xFF1E2B36),
        ),
        actions: [
          IconButton(
            onPressed: () {
              Navigator.of(context)
                  .push(
                    MaterialPageRoute(builder: (_) => const AccountPage()),
                  )
                  .then((_) => _loadUserName());
            },
            icon: const Icon(Icons.account_circle_outlined, size: 30),
          ),
        ],
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 8),
              const Text(
                'Your health, our priority',
                style: TextStyle(fontSize: 16, color: Color(0xFF4F5D75)),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: _HealthMetricCard(
                      title: 'Oxygen Saturation',
                      value: _spo2?.toString() ?? '--',
                      unit: '%SpO₂',
                      color: const Color(0xFFCFE8FF),
                      icon: Icons.favorite,
                      iconColor: const Color(0xFF2B7DE9),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _HealthMetricCard(
                      title: 'Heart Rate',
                      value: _bpm?.toString() ?? '--',
                      unit: 'bpm',
                      color: const Color(0xFFF7D7DF),
                      icon: Icons.favorite_outline,
                      iconColor: const Color(0xFFEC5D6A),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Icon(
                    _bluetoothConnected ? Icons.bluetooth_connected : Icons.bluetooth_disabled,
                    color: _bluetoothConnected ? Colors.green : Colors.orange,
                    size: 14,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _bluetoothConnected ? 'Bluetooth Connected' : 'Bluetooth Disconnected',
                    style: TextStyle(
                      color: _bluetoothConnected ? const Color(0xFF2E7D32) : const Color(0xFFB26A00),
                    ),
                  ),
                  const Spacer(),
                  Text(
                    _lastUpdated == null
                        ? 'No reading yet'
                        : 'Last updated: ${TimeOfDay.fromDateTime(_lastUpdated!).format(context)}',
                    style: const TextStyle(color: Color(0xFF64748B)),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Notifications received: $_notificationCount  •  Valid readings: $_receivedPacketCount',
                style: const TextStyle(color: Color(0xFF64748B)),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF2B7DE9),
                    side: const BorderSide(color: Color(0xFF2B7DE9)),
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                  ),
                  onPressed: _bluetoothBusy ? null : _handleBluetooth,
                  icon: const Icon(Icons.bluetooth_searching_rounded),
                  label: Text(_bluetoothBusy
                  ? 'Please wait...'
                  : _bluetoothConnected
                      ? 'Disconnect'
                      : 'Connect',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF2B7DE9),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                  ),
                  onPressed: () {
                    if (!_bluetoothConnected && !_bluetoothBusy) {
                    _handleBluetooth();
                    }
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const HistoryPage()),
                    );
                  },
                  child: const Text(
                    'Start Monitoring',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Recent Readings',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1E2B36),
                    ),
                  ),
                  TextButton(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const HistoryPage()),
                      );
                    },
                    child: const Text('View All'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (recentReadings.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Text(
                    'No saved readings yet.',
                    style: TextStyle(color: Color(0xFF64748B)),
                  ),
                )
              else
                ...recentReadings.map((reading) {
                  final time = TimeOfDay.fromDateTime(reading.timestamp).format(context);
                  return Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.03),
                          blurRadius: 8,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        Text(
                          time,
                          style: const TextStyle(
                            fontSize: 16,
                            color: Color(0xFF1E2B36),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Spacer(),
                        Text(
                          '${reading.spo2}%',
                          style: const TextStyle(
                            fontSize: 16,
                            color: Color(0xFF2B7DE9),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(width: 18),
                        Text(
                          '${reading.heartRate} bpm',
                          style: const TextStyle(
                            fontSize: 16,
                            color: Color(0xFF1E2B36),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const Icon(Icons.chevron_right, color: Color(0xFF64748B)),
                      ],
                    ),
                  );
                }),
              const SizedBox(height: 16),
              Text(
                'Debug Info',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E2B36),
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.03),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Packets Received: $_receivedPacketCount',
                      style: const TextStyle(
                        fontSize: 16,
                        color: Color(0xFF1E2B36),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Last Payload: $_lastPayload',
                      style: const TextStyle(
                        fontSize: 16,
                        color: Color(0xFF1E2B36),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _dataNotificationsEnabled
                          ? 'Data notifications active (FFE1)'
                          : 'Data notifications not active',
                      style: TextStyle(
                        color: _dataNotificationsEnabled
                            ? const Color(0xFF2E7D32)
                            : const Color(0xFFB26A00),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HealthMetricCard extends StatelessWidget {
  const _HealthMetricCard({
    required this.title,
    required this.value,
    required this.unit,
    required this.color,
    required this.icon,
    required this.iconColor,
  });

  final String title;
  final String value;
  final String unit;
  final Color color;
  final IconData icon;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.35),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: iconColor),
              ),
              const Spacer(),
            ],
          ),
          const SizedBox(height: 18),
          Text(
            title,
            style: const TextStyle(
              fontSize: 15,
              color: Color(0xFF1E2B36),
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                value,
                style: const TextStyle(
                  fontSize: 36,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF1E2B36),
                ),
              ),
              const SizedBox(width: 6),
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  unit,
                  style: const TextStyle(
                    fontSize: 14,
                    color: Color(0xFF4F5D75),
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
