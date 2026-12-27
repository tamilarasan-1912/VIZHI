import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:storage/storage.dart';

/// Local SQLite storage (ADR-007) for settings and privacy-safe diagnostics.
class VizhiSqliteStore implements VizhiStorageRepository {
  static const String _dbName = 'vizhi_local.db';
  static Database? _db;

  Future<Database> _open() async {
    if (_db != null && _db!.isOpen) return _db!;
    final String dir = await getDatabasesPath();
    final String path = p.join(dir, _dbName);
    _db = await openDatabase(
      path,
      version: 1,
      onCreate: (Database db, int version) async {
        await db.execute(
          'CREATE TABLE user_settings ('
          'id INTEGER PRIMARY KEY, '
          'language_code TEXT NOT NULL, '
          'speech_rate REAL NOT NULL, '
          'disclaimer_accepted INTEGER NOT NULL, '
          'haptics_enabled INTEGER NOT NULL'
          ')',
        );
        await db.execute(
          'CREATE TABLE runtime_diagnostics ('
          'id INTEGER PRIMARY KEY AUTOINCREMENT, '
          'ts_ms INTEGER NOT NULL, '
          'p50_ms INTEGER NOT NULL, '
          'p95_ms INTEGER NOT NULL, '
          'profile TEXT NOT NULL'
          ')',
        );
      },
    );
    return _db!;
  }

  @override
  Future<VizhiUserSettings> loadSettings() async {
    try {
      final Database db = await _open();
      final List<Map<String, Object?>> rows = await db.query(
        'user_settings',
        where: 'id = ?',
        whereArgs: <Object>[1],
        limit: 1,
      );
      if (rows.isEmpty) return const VizhiUserSettings();
      return VizhiUserSettings.fromMap(rows.first);
    } catch (_) {
      return const VizhiUserSettings();
    }
  }

  @override
  Future<void> saveSettings(VizhiUserSettings settings) async {
    try {
      final Database db = await _open();
      await db.insert(
        'user_settings',
        settings.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (_) {
      // Safe no-op in widget test environments without native sqflite.
    }
  }

  @override
  Future<void> logDiagnosticSample({
    required int p50Ms,
    required int p95Ms,
    required String profile,
  }) async {
    try {
      final Database db = await _open();
      await db.insert('runtime_diagnostics', <String, Object?>{
        'ts_ms': DateTime.now().millisecondsSinceEpoch,
        'p50_ms': p50Ms,
        'p95_ms': p95Ms,
        'profile': profile,
      });
    } catch (_) {}
  }

  @override
  Future<void> clearAll() async {
    try {
      if (_db != null && _db!.isOpen) {
        await _db!.close();
        _db = null;
      }
      final String dir = await getDatabasesPath();
      await deleteDatabase(p.join(dir, _dbName));
    } catch (_) {}
  }
}
