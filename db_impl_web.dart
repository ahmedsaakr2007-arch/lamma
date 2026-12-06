import 'package:sqflite_common/sqlite_api.dart';
import 'package:sqflite_common_ffi_web/sqflite_ffi_web.dart';

DatabaseFactory get factory => databaseFactoryFfiWeb;

Future<String> dbPath(String name) async => name;
