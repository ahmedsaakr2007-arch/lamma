import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

DatabaseFactory get factory => databaseFactory;

Future<String> dbPath(String name) async => p.join(await getDatabasesPath(), name);
