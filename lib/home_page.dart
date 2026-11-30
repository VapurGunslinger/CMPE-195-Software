import 'package:flutter/material.dart';

import 'account_page.dart';
import 'auth_storage.dart';
import 'history_page.dart';

import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
 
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
 
  bool _bluetoothConnected = false; // you may already have this one
  bool _bluetoothBusy = false;
  String _lastReading = '--';
 
  BluetoothDevice? _device;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  StreamSubscription<List<int>>? _dataSub;

  @override
  void initState() {
    super.initState();
    _loadUserName();
  }

  Future<void> _loadUserName() async {
    final account = await AuthStorage.getSavedAccount();
    if (!mounted) return;
    setState(() {
      _userName = account['name'] ?? 'Name';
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
    // 1. Make sure Bluetooth is on.
    final adapterState = await FlutterBluePlus.adapterState.first;
    if (adapterState != BluetoothAdapterState.on) {
      try {
        await FlutterBluePlus.turnOn(); // Android only
      } catch (_) {
        throw Exception('Bluetooth is turned off.');
      }
    }
 
    // 2. Scan until we find the CC2340 by name.
    final completer = Completer<BluetoothDevice>();
 
    final scanSub = FlutterBluePlus.scanResults.listen((results) {
      for (final r in results) {
        if (r.device.platformName == _deviceName && !completer.isCompleted) {
          completer.complete(r.device);
        }
      }
    });
 
    await FlutterBluePlus.startScan(timeout: const Duration(seconds: 10));
 
    BluetoothDevice device;
    try {
      device = await completer.future.timeout(const Duration(seconds: 10));
    } on TimeoutException {
      throw Exception('Device not found. Make sure it is on and in range.');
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
    _connSub = device.connectionState.listen((state) {
      if (state == BluetoothConnectionState.disconnected && mounted) {
        _dataSub?.cancel();
        _dataSub = null;
        setState(() {
          _bluetoothConnected = false;
          _lastReading = '--';
        });
      }
    });
 
    // 5. Discover services and find the data characteristic.
    final services = await device.discoverServices();
 
    BluetoothCharacteristic? dataChar;
    for (final service in services) {
      if (service.uuid != _serviceUuid) continue;
      for (final c in service.characteristics) {
        if (c.uuid == _dataCharUuid) dataChar = c;
      }
    }
    if (dataChar == null) {
      throw Exception('Data characteristic not found. Check the UUIDs.');
    }
 
    // 6. Read data: subscribe to notifications, or read once.
    if (dataChar.properties.notify || dataChar.properties.indicate) {
      await dataChar.setNotifyValue(true);
      _dataSub =  dataChar.onValueReceived.listen(_onDataReceived);
    } else if (dataChar.properties.read) {
      _onDataReceived(await dataChar.read());
    } else {
      throw Exception('Characteristic is neither readable nor notifiable.');
    }
 
    if (mounted) setState(() => _bluetoothConnected = true);
  }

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
 
    if (mounted) {
      setState(() {
        _bluetoothConnected = false;
        _lastReading = '--';
      });
    }
  }

void _onDataReceived(List<int> bytes) {
    int? _spo2;
    int? _bpm;
    int? _R;
    DateTime? _lastUpdated;
    final List<Map<String, String>> _recent = [];   // add these near line 28

    void _onDataReceived(List<int> bytes) {
      if (bytes.length < 3 || !mounted) return;
      final now = DateTime.now();
      setState(() {
        _spo2 = bytes[0];
        _bpm = bytes[1];
        _R=bytes[2];
        _lastUpdated = now;
        _recent.insert(0, {
          'time': TimeOfDay.fromDateTime(now).format(context),
          'spo2': '${bytes[0]}%',
          'bpm': '${bytes[1]} bpm',
          'R':'${bytes[2]} rms',

        });
        if (_recent.length > 4) _recent.removeLast();
      });
    }
  }
 
  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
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
                children: const [
                  Expanded(
                    child: _HealthMetricCard(
                      title: 'Oxygen Saturation',
                      value: '98',
                      unit: '%SpO₂',
                      color: Color(0xFFCFE8FF),
                      icon: Icons.favorite,
                      iconColor: Color(0xFF2B7DE9),
                    ),
                  ),
                  SizedBox(width: 12),
                  Expanded(
                    child: _HealthMetricCard(
                      title: 'Heart Rate',
                      value: '72',
                      unit: 'bpm',
                      color: Color(0xFFF7D7DF),
                      icon: Icons.favorite_outline,
                      iconColor: Color(0xFFEC5D6A),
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
                  const Text('Last updated: 9:41 AM', style: TextStyle(color: Color(0xFF64748B))),
                ],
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
              ...List.generate(4, (index) {
                final readings = [
                  {'time': '9:40 AM', 'spo2': '98%', 'bpm': '72 bpm'},
                  {'time': '9:39 AM', 'spo2': '97%', 'bpm': '70 bpm'},
                  {'time': '9:38 AM', 'spo2': '98%', 'bpm': '73 bpm'},
                  {'time': '9:37 AM', 'spo2': '96%', 'bpm': '68 bpm'},
                ];
                final item = readings[index];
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
                      )
                    ],
                  ),
                  child: Row(
                    children: [
                      Text(
                        item['time']!,
                        style: const TextStyle(
                          fontSize: 16,
                          color: Color(0xFF1E2B36),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      Text(
                        item['spo2']!,
                        style: const TextStyle(
                          fontSize: 16,
                          color: Color(0xFF2B7DE9),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(width: 18),
                      Text(
                        item['bpm']!,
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
