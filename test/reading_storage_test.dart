import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:pulse_oximeter_app/reading_storage.dart';

void main() {
  late Directory tempDirectory;

  setUp(() async {
    tempDirectory = await Directory.systemTemp.createTemp('hive_test');
    Hive.init(tempDirectory.path);
    await Hive.openBox(ReadingStorage.boxName);
  });

  tearDown(() async {
    await Hive.close();
    await tempDirectory.delete(recursive: true);
  });

  test('saves and retrieves a pulse reading', () async {
    final reading = PulseReading(
      timestamp: DateTime(2026, 11, 30, 10, 30),
      spo2: 98,
      heartRate: 72,
      rms: 123,
    );

    await ReadingStorage.save(reading);

    final latest = ReadingStorage.getLatest();
    expect(latest, isNotNull);
    expect(latest!.spo2, 98);
    expect(latest.heartRate, 72);
  });

  test('parses CSV and raw Arduino pulse packets', () {
    final csv = ReadingStorage.parsePulsePacket([for (final byte in '98,72,123'.codeUnits) byte]);
    expect(csv, isNotNull);
    expect(csv!.spo2, 98);
    expect(csv.heartRate, 72);

    final raw = ReadingStorage.parsePulsePacket([97, 75, 123]);
    expect(raw, isNotNull);
    expect(raw!.spo2, 97);
    expect(raw.heartRate, 75);
  });

  test('parses framed binary and JSON-like packets', () {
    final framed = ReadingStorage.parsePulsePacket([0, 98, 72]);
    expect(framed, isNotNull);
    expect(framed!.spo2, 98);
    expect(framed.heartRate, 72);

    final jsonText = ReadingStorage.parsePulsePacket('{"spo2":97,"bpm":75}'.codeUnits);
    expect(jsonText, isNotNull);
    expect(jsonText!.spo2, 97);
    expect(jsonText.heartRate, 75);
  });

  test('stores consecutive readings instead of replacing the first', () async {
    await ReadingStorage.save(PulseReading(
      timestamp: DateTime.now(),
      spo2: 98,
      heartRate: 72,
    ),);
    await ReadingStorage.save(PulseReading(
      timestamp: DateTime.now().add(const Duration(milliseconds: 100)),
      spo2: 97,
      heartRate: 75,
    ),);

    expect(ReadingStorage.getAll(), hasLength(2));
  });

  test('handles rapid consecutive notifications', () async {
    final operations = <Future<void>>[];

    for (var i = 0; i < 20; i++) {
      operations.add(ReadingStorage.save(PulseReading(
        timestamp: DateTime.now().add(Duration(milliseconds: i)),
        spo2: 98 - i % 3,
        heartRate: 72 + i % 5,
      )));
    }

    await Future.wait(operations);
    expect(ReadingStorage.getAll(), hasLength(20));
  });

  test('parses Arduino println CSV packets with CRLF', () {
    final packet = ReadingStorage.parsePulsePacket(
      '98,72\r\n'.codeUnits,
    );

    expect(packet, isNotNull);
    expect(packet!.spo2, 98);
    expect(packet.heartRate, 72);
  });

  test('parses the Arduino sketch labeled output (BPM before SpO2, floats)', () {
    final packet = ReadingStorage.parsePulseLine(
      'IR:523,RED:498,IR_AC:3.21,BPM:72.50,R:0.612,SpO2:94.70',
    );
    expect(packet, isNotNull);
    expect(packet!.spo2, 95);
    expect(packet.heartRate, 73);

    // SpO2 estimate above 100 is clamped.
    final high = ReadingStorage.parsePulseLine(
      'IR:600,RED:550,IR_AC:-1.00,BPM:80.00,R:0.200,SpO2:105.00',
    );
    expect(high!.spo2, 100);

    // Warm-up lines (BPM/SpO2 still 0) are ignored, not misread from IR/RED.
    expect(
      ReadingStorage.parsePulseLine('IR:523,RED:498,IR_AC:3.21,BPM:0.00,R:0.000,SpO2:0.00'),
      isNull,
    );
  });

  test('does not misread partial text chunks as binary readings', () {
    // A 20-byte BLE chunk from the middle of a line.
    expect(ReadingStorage.parsePulsePacket('IR:523,RED:498,IR_A'.codeUnits), isNull);
  });

  test('parses Serial Monitor output with a Sent prefix', () {
    final packet = ReadingStorage.parsePulsePacket(
      'Sent: 98, 72'.codeUnits,
    );

    expect(packet, isNotNull);
    expect(packet!.spo2, 98);
    expect(packet.heartRate, 72);
  });
}
