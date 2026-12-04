import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// Os 4 visuais do player.
enum PlayerStyle { vinyl, glass, neon, wave }

/// Guarda no SQLite o estilo do player escolhido pelo usuário.
///
/// Ordem de prioridade ao resolver o estilo de uma música:
///   1. estilo escolhido para aquela música
///   2. estilo padrão ("usar em todas as músicas")
///   3. automático (varia por música: id % 4)
///
/// Tudo é carregado em memória na abertura, então [resolve] é síncrono e
/// barato de chamar dentro do build(). Se o banco falhar por algum motivo,
/// o app continua funcionando (só não persiste entre sessões).
class PlayerStyleStore extends ChangeNotifier {
  PlayerStyleStore._();
  static final PlayerStyleStore instance = PlayerStyleStore._();

  static const _dbName = 'player_styles.db';
  static const _songTable = 'song_styles';
  static const _settingsTable = 'style_settings';
  static const _defaultKey = 'default_style';

  Database? _db;
  Future<void>? _initFuture;

  final Map<int, PlayerStyle> _bySong = {};
  PlayerStyle? _default;

  /// Pode ser chamado várias vezes; só abre o banco na primeira.
  /// Ideal chamar no main() antes do runApp pra evitar "piscar" de estilo.
  Future<void> init() => _initFuture ??= _open();

  Future<void> _open() async {
    try {
      final path = p.join(await getDatabasesPath(), _dbName);
      final db = await openDatabase(
        path,
        version: 1,
        onCreate: (db, _) async {
          await db.execute(
            'CREATE TABLE $_songTable ('
            'song_id INTEGER PRIMARY KEY, '
            'style TEXT NOT NULL)',
          );
          await db.execute(
            'CREATE TABLE $_settingsTable ('
            'key TEXT PRIMARY KEY, '
            'value TEXT NOT NULL)',
          );
        },
      );

      final styles = PlayerStyle.values.asNameMap();

      for (final row in await db.query(_songTable)) {
        final style = styles[row['style'] as String?];
        if (style != null) _bySong[row['song_id'] as int] = style;
      }

      final settings = await db.query(
        _settingsTable,
        where: 'key = ?',
        whereArgs: [_defaultKey],
        limit: 1,
      );
      if (settings.isNotEmpty) {
        _default = styles[settings.first['value'] as String?];
      }

      _db = db;
      notifyListeners();
    } catch (e) {
      debugPrint('PlayerStyleStore: falha ao abrir o banco: $e');
    }
  }

  // ------------------------------------------------------------------ leitura

  PlayerStyle? get defaultStyle => _default;

  bool hasSongStyle(int songId) => _bySong.containsKey(songId);

  PlayerStyle resolve(int songId) =>
      _bySong[songId] ??
      _default ??
      PlayerStyle.values[songId.abs() % PlayerStyle.values.length];

  // ----------------------------------------------------------------- escrita

  /// Fixa um estilo para uma música específica.
  Future<void> setSongStyle(int songId, PlayerStyle style) async {
    _bySong[songId] = style;
    notifyListeners();
    try {
      await _db?.insert(
        _songTable,
        {'song_id': songId, 'style': style.name},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } catch (e) {
      debugPrint('PlayerStyleStore: falha ao salvar estilo da música: $e');
    }
  }

  /// Remove a escolha da música (volta ao padrão/automático).
  Future<void> clearSongStyle(int songId) async {
    if (_bySong.remove(songId) == null) return;
    notifyListeners();
    try {
      await _db?.delete(_songTable, where: 'song_id = ?', whereArgs: [songId]);
    } catch (e) {
      debugPrint('PlayerStyleStore: falha ao remover estilo da música: $e');
    }
  }

  /// Estilo padrão pras músicas sem escolha própria. `null` volta ao automático.
  Future<void> setDefaultStyle(PlayerStyle? style) async {
    _default = style;
    notifyListeners();
    try {
      if (style == null) {
        await _db?.delete(
          _settingsTable,
          where: 'key = ?',
          whereArgs: [_defaultKey],
        );
      } else {
        await _db?.insert(
          _settingsTable,
          {'key': _defaultKey, 'value': style.name},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    } catch (e) {
      debugPrint('PlayerStyleStore: falha ao salvar estilo padrão: $e');
    }
  }
}
