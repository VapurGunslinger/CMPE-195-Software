import 'package:hive_ce_flutter/hive_flutter.dart';

part 'users.g.dart';
@HiveType(typeId: 1)
class Users extends HiveObject {
  @HiveField(0, defaultValue: 'John Doe')
  String name;

  @HiveField(1)
  final String email;

  @HiveField(2)
  final String password;

  @HiveField(3, defaultValue: 0)
  double spO2;

  @HiveField(4,defaultValue: 0)
  int hR;

  @HiveField(5)
  DateTime? createdAt;

  Users({required this.name,required this.email, required this.password, required this.spO2, required this.hR, DateTime? createdAt})
      : createdAt = createdAt ?? DateTime.now();
}