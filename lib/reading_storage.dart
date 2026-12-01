import 'package:hive_flutter/hive_flutter.dart';

class PulseReading {
  const PulseReading({
    required this.timestamp,
    required this.spo2,
    required this.heartRate,
    this.rms,
  });

  final DateTime timestamp;
  final int spo2;
  final int heartRate;
  final int? rms;

  Map<String, dynamic> toMap() => {
        'timestamp': timestamp.toIso8601String(),
        'spo2': spo2,
        'heartRate': heartRate,
        'rms': rms,
      };

  static PulseReading? fromMap(Object? value) {
    if (value is! Map) return null;

    final timestamp = DateTime.tryParse(value['timestamp']?.toString() ?? '');
    final spo2 = int.tryParse(value['spo2']?.toString() ?? '');
    final heartRate = int.tryParse(value['heartRate']?.toString() ?? '');
    final rms = int.tryParse(value['rms']?.toString() ?? '');

    if (timestamp == null || spo2 == null || heartRate == null) return null;

    return PulseReading(
      timestamp: timestamp,
      spo2: spo2,
      heartRate: heartRate,
      rms: rms,
    );
  }
}

class ReadingStorage {
  static const String boxName = 'pulse_readings';
  static const int maxSavedReadings = 1000;
  static const Duration historyWindow = Duration(days: 7);

  static Box get box => Hive.box(boxName);

  static Future<void> init() async {
    await Hive.initFlutter();
    await Hive.openBox(boxName);
  }

  static Future<void> _saveQueue = Future<void>.value();

  static Future<void> save(PulseReading reading) {
    final operation = _saveQueue.then((_) async {
      await deleteOlderThan(DateTime.now().subtract(historyWindow));
      await box.add(reading.toMap());

      if (box.length > maxSavedReadings) {
        final recordsToDelete = box.length - maxSavedReadings;
        for (var i = 0; i < recordsToDelete; i++) {
          await box.deleteAt(0);
        }
      }
    });

    _saveQueue = operation.catchError((Object _) {});
    return operation;
  }

  static Future<void> deleteOlderThan(DateTime cutoff) async {
    final keysToDelete = <dynamic>[];

    for (final key in box.keys) {
      final reading = fromMap(box.get(key));
      if (reading != null && reading.timestamp.isBefore(cutoff)) {
        keysToDelete.add(key);
      }
    }

    for (final key in keysToDelete) {
      await box.delete(key);
    }
  }

  static List<PulseReading> getAll() {
    return box.values
        .map(PulseReading.fromMap)
        .whereType<PulseReading>()
        .toList()
      ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
  }

  static PulseReading? getLatest() {
    final readings = getAll();
    return readings.isEmpty ? null : readings.first;
  }

  static PulseReading? fromMap(Object? value) => PulseReading.fromMap(value);

  static bool isPrintable(List<int> bytes) => bytes.every(
      (byte) => (byte >= 32 && byte <= 126) || byte == 10 || byte == 13 || byte == 9);

  /// Parses a binary packet: [spo2, heartRate, rms?].
  /// Text data must go through [parsePulseLine] one complete line at a time.
  static ({int spo2, int heartRate, int? rms})? parsePulsePacket(List<int> bytes) {
    if (bytes.length < 2) return null;
    if (isPrintable(bytes)) {
      final textPacket = parsePulseLine(String.fromCharCodes(bytes));
      // Short packets like [97, 75, 123] happen to be printable ASCII but
      // are really binary; longer printable data is always treated as text.
      if (textPacket != null || bytes.length > 3) return textPacket;
    }
    for (var i = 0; i < bytes.length - 1; i++) {
      final packet = _validated(
        bytes[i].toDouble(),
        bytes[i + 1].toDouble(),
        i + 2 < bytes.length ? bytes[i + 2] : null,
      );
      if (packet != null) return packet;
    }
    return null;
  }

  /// Parses one text line. Supports labeled output from the Arduino sketch,
  /// e.g. "IR:523,RED:498,IR_AC:3.21,BPM:72.50,R:0.612,SpO2:94.70"
  /// (keys in any order, float values), or plain "spo2,bpm[,rms]".
  static ({int spo2, int heartRate, int? rms})? parsePulseLine(String line) {
    final text = line.trim();
    if (text.isEmpty) return null;

    final fields = <String, double>{};
    final pair = RegExp(r'([A-Za-z][A-Za-z0-9_ ]*)"?\s*[:=]\s*"?(-?\d+(?:\.\d+)?)');
    for (final m in pair.allMatches(text)) {
      final key = m.group(1)!.toLowerCase().replaceAll(RegExp(r'[\s_]'), '');
      fields[key] = double.parse(m.group(2)!);
    }

    double? pick(List<String> keys) {
      for (final k in keys) {
        if (fields.containsKey(k)) return fields[k];
      }
      return null;
    }

    final spo2 = pick(const ['spo2', 'o2', 'oxygen']);
    final heartRate = pick(const ['bpm', 'hr', 'heartrate', 'pulse']);
    if (spo2 != null || heartRate != null) {
      if (spo2 == null || heartRate == null) return null;
      return _validated(spo2, heartRate, pick(const ['rms'])?.round());
    }

    final nums = RegExp(r'-?\d+(?:\.\d+)?')
        .allMatches(text)
        .map((m) => double.parse(m.group(0)!))
        .toList();
    if (nums.length < 2) return null;
    return _validated(nums[0], nums[1], nums.length >= 3 ? nums[2].round() : null);
  }

  static ({int spo2, int heartRate, int? rms})? _validated(
      double spo2Raw, double heartRateRaw, int? rms) {
    final heartRate = heartRateRaw.round();
    // The Arduino reports 0 until it has detected a beat / finished a window.
    if (spo2Raw <= 0 || heartRate <= 0) return null;
    // The sketch's estimate (110 - 25R) can exceed 100%.
    final spo2 = spo2Raw.round().clamp(0, 100);
    if (spo2 < 50 || heartRate < 30 || heartRate > 250) return null;
    return (spo2: spo2, heartRate: heartRate, rms: rms);
  }
}
