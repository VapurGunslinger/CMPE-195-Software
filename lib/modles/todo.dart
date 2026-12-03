import 'package:hive_ce_flutter/hive_flutter.dart';
part 'todo.g.dart';

@HiveType(typeId: 0) // unique across your entire app
class Todo extends HiveObject {
  @HiveField(0)
  String title;

  @HiveField(1, defaultValue: false)
  bool done;

  @HiveField(2)
  DateTime? createdAt;

  Todo({required this.title, this.done = false, DateTime? createdAt})
      : createdAt = createdAt ?? DateTime.now();
}