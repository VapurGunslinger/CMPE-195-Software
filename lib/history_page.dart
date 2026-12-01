import 'dart:async';
import 'package:flutter/material.dart';
import 'reading_storage.dart';

class HistoryPage extends StatefulWidget {
  const HistoryPage({super.key});

  @override
  State<HistoryPage> createState() => _HistoryPageState();
}

class _HistoryPageState extends State<HistoryPage> {
  List<PulseReading> _readings = [];
  StreamSubscription? _boxSubscription;

  @override
  void initState() {
    super.initState();
    _loadReadings();
    _boxSubscription = ReadingStorage.box.watch().listen((_) => _loadReadings());
  }

  void _loadReadings() {
    setState(() {
      _readings = ReadingStorage.getAll();
    });
  }

  @override
  void dispose() {
    _boxSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filterReadings();
    final chart = _aggregateReadings(filtered);
    final averageSpo2 = filtered.isEmpty
        ? '--'
        : '${(filtered.fold<int>(0, (sum, item) => sum + item.spo2) / filtered.length).round()}%';
    final averageHeart = filtered.isEmpty
        ? '--'
        : '${(filtered.fold<int>(0, (sum, item) => sum + item.heartRate) / filtered.length).round()} bpm';

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: const Text('History'),
        titleTextStyle: const TextStyle(
          fontSize: 28,
          fontWeight: FontWeight.w700,
          color: Color(0xFF1E2B36),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'View your oxygen and heart rate trends',
                style: TextStyle(fontSize: 16, color: Color(0xFF4F5D75)),
              ),
              const SizedBox(height: 16),
              Row(
                children: const [
                  _FilterChip(label: 'Last 7 Days', selected: true),
                ],
              ),
              const SizedBox(height: 18),
              _TrendCard(
                title: 'Oxygen Readings (SpO₂)',
                values: chart.spo2,
                labels: chart.labels,
                color: const Color(0xFF2B7DE9),
              ),
              const SizedBox(height: 18),
              _TrendCard(
                title: 'Heart Rate (bpm)',
                values: chart.heart,
                labels: chart.labels,
                color: const Color(0xFFEC5D6A),
              ),
              const SizedBox(height: 16),
              Text(
                'Average Readings (This Week)',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1E2B36),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _AverageCard(
                      label: 'SpO₂',
                      value: averageSpo2,
                      accent: const Color(0xFF2B7DE9),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _AverageCard(
                      label: 'Heart Rate',
                      value: averageHeart,
                      accent: const Color(0xFFEC5D6A),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const AllReadingsPage()),
                    );
                  },
                  icon: const Icon(Icons.list_alt_rounded),
                  label: const Text('View All Recorded Readings'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF2B7DE9),
                    side: const BorderSide(color: Color(0xFF2B7DE9)),
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<PulseReading> _filterReadings() {
    final now = DateTime.now();
    final cutoff = now.subtract(const Duration(days: 7));

    return _readings.where((reading) => !reading.timestamp.isBefore(cutoff)).toList();
  }

  ({List<int> spo2, List<int> heart, List<String> labels}) _aggregateReadings(
    List<PulseReading> readings,
  ) {
    final groups = <String, List<PulseReading>>{};

    for (final reading in readings) {
      final key = '${reading.timestamp.year}-${reading.timestamp.month.toString().padLeft(2, '0')}-${reading.timestamp.day.toString().padLeft(2, '0')}';
      groups.putIfAbsent(key, () => []).add(reading);
    }

    final keys = groups.keys.toList()..sort();
    final spo2 = <int>[];
    final heart = <int>[];
    final labels = <String>[];

    for (final key in keys) {
      final values = groups[key]!;
      spo2.add((values.fold<int>(0, (sum, item) => sum + item.spo2) / values.length).round());
      heart.add((values.fold<int>(0, (sum, item) => sum + item.heartRate) / values.length).round());

      final parts = key.split('-');
      labels.add('${int.parse(parts[1])}/${int.parse(parts[2])}');
    }

    return (spo2: spo2, heart: heart, labels: labels);
  }
}

class _TrendCard extends StatelessWidget {
  const _TrendCard({
    required this.title,
    required this.values,
    required this.labels,
    required this.color,
  });

  final String title;
  final List<int> values;
  final List<String> labels;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: Color(0xFF1E2B36),
            ),
          ),
          const SizedBox(height: 10),
          if (values.isEmpty)
            const SizedBox(
              height: 120,
              child: Center(
                child: Text(
                  'No readings recorded yet',
                  style: TextStyle(color: Color(0xFF64748B)),
                ),
              ),
            )
          else
            SizedBox(
              height: 120,
              child: CustomPaint(
                painter: _LineChartPainter(values: values, color: color),
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: labels
                        .map(
                          (label) => Text(
                            label,
                            style: const TextStyle(
                              fontSize: 10,
                              color: Color(0xFF64748B),
                            ),
                          ),
                        )
                        .toList(),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _AverageCard extends StatelessWidget {
  const _AverageCard({
    required this.label,
    required this.value,
    required this.accent,
  });

  final String label;
  final String value;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: 14,
              color: Color(0xFF64748B),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            value,
            style: TextStyle(
              fontSize: 26,
              fontWeight: FontWeight.w800,
              color: accent,
            ),
          ),
        ],
      ),
    );
  }
}

class _LineChartPainter extends CustomPainter {
  const _LineChartPainter({required this.values, required this.color});

  final List<int> values;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke;

    final path = Path();
    final max = values.reduce((a, b) => a > b ? a : b).toDouble();
    final min = values.reduce((a, b) => a < b ? a : b).toDouble();
    final range = (max - min).clamp(1, 1000).toDouble();

    for (var i = 0; i < values.length; i++) {
      final x = values.length == 1 ? size.width / 2 : size.width * (i / (values.length - 1));
      final y = size.height -
          ((values[i].toDouble() - min) / range) * (size.height - 20) -
          10;

      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }

    canvas.drawPath(path, paint);

    final dotPaint = Paint()..color = color;
    for (var i = 0; i < values.length; i++) {
      final x = values.length == 1 ? size.width / 2 : size.width * (i / (values.length - 1));
      final y = size.height -
          ((values[i].toDouble() - min) / range) * (size.height - 20) -
          10;
      canvas.drawCircle(Offset(x, y), 4, dotPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _LineChartPainter oldDelegate) => true;
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
  });

  final String label;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: selected ? const Color(0xFF2B7DE9) : Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: const Color(0xFF2B7DE9),
          width: 2,
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: selected ? Colors.white : const Color(0xFF2B7DE9),
        ),
      ),
    );
  }
}

class AllReadingsPage extends StatefulWidget {
  const AllReadingsPage({super.key});

  @override
  State<AllReadingsPage> createState() => _AllReadingsPageState();
}

class _AllReadingsPageState extends State<AllReadingsPage> {
  StreamSubscription? _boxSubscription;
  List<PulseReading> _readings = [];

  @override
  void initState() {
    super.initState();
    _loadReadings();
    _boxSubscription = ReadingStorage.box.watch().listen((_) => _loadReadings());
  }

  void _loadReadings() {
    final cutoff = DateTime.now().subtract(ReadingStorage.historyWindow);
    if (!mounted) return;
    setState(() {
      _readings = ReadingStorage.getAll()
          .where((reading) => !reading.timestamp.isBefore(cutoff))
          .toList();
    });
  }

  @override
  void dispose() {
    _boxSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('All Recorded Readings'),
        titleTextStyle: const TextStyle(
          fontSize: 24,
          fontWeight: FontWeight.w700,
          color: Color(0xFF1E2B36),
        ),
      ),
      body: _readings.isEmpty
          ? const Center(
              child: Text(
                'No readings from the last 7 days',
                style: TextStyle(color: Color(0xFF64748B)),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.all(16),
              itemCount: _readings.length,
              separatorBuilder: (context, index) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final reading = _readings[index];
                final date = '${reading.timestamp.month}/${reading.timestamp.day}/${reading.timestamp.year}';
                final time = TimeOfDay.fromDateTime(reading.timestamp).format(context);

                return Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '$date • $time',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF1E2B36),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'SpO₂ ${reading.spo2}%  •  Heart rate ${reading.heartRate} bpm',
                              style: const TextStyle(color: Color(0xFF64748B)),
                            ),
                          ],
                        ),
                      ),
                      const Icon(Icons.favorite, color: Color(0xFFEC5D6A)),
                    ],
                  ),
                );
              },
            ),
    );
  }
}
