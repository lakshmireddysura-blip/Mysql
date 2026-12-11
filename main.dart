import 'dart:io';
import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:csv/csv.dart';

void main() {
  runApp(const MySqlMobileApp());
}

class MySqlMobileApp extends StatelessWidget {
  const MySqlMobileApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'MySQL Mobile Workbench',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F1115),
        primaryColor: const Color(0xFF00E676),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF181B20),
          elevation: 2,
        ),
      ),
      home: const SingleWindowSqlWorkbench(),
    );
  }
}

class SingleWindowSqlWorkbench extends StatefulWidget {
  const SingleWindowSqlWorkbench({super.key});

  @override
  State<SingleWindowSqlWorkbench> createState() => _SingleWindowSqlWorkbenchState();
}

class _SingleWindowSqlWorkbenchState extends State<SingleWindowSqlWorkbench> {
  Database? _db;
  String _activeDbName = 'default_db';
  String _dbFilePath = '';

  final TextEditingController _editorController = TextEditingController(
    text:
        "CREATE TABLE IF NOT EXISTS students (\n"
        "  id INT PRIMARY KEY AUTO_INCREMENT,\n"
        "  name VARCHAR(100),\n"
        "  course VARCHAR(50),\n"
        "  marks DOUBLE\n"
        ");\n\n"
        "INSERT INTO students (name, course, marks) VALUES ('Aarav', 'Computer Science', 92.5);\n"
        "insert into students (name, course, marks) values ('Diya', 'Data Science', 95.0);\n\n"
        "DESCRIBE students;\n"
        "SELECT * FROM students;",
  );

  List<Map<String, dynamic>> _resultRows = [];
  List<String> _executionLogs = [];
  String _statusBanner = 'Engine ready. Supports UPPERCASE & lowercase MySQL commands.';
  bool _hasError = false;
  double _splitRatio = 0.48; // Adjustable split between editor and output in the same window

  @override
  void initState() {
    super.initState();
    _switchDatabase('default_db');
  }

  Future<void> _switchDatabase(String dbName) async {
    final cleanName = dbName.replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
    final dir = await getDatabasesPath();
    final path = p.join(dir, '$cleanName.db');
    await _db?.close();
    _db = await openDatabase(path, version: 1);
    setState(() {
      _activeDbName = cleanName;
      _dbFilePath = path;
      _hasError = false;
      _statusBanner = 'Active Database: $_activeDbName';
    });
  }

  /// Translates MySQL dialect syntax into SQLite-compatible SQL while preserving case-insensitivity
  String _translateMySqlToSqlite(String stmt) {
    String trimmed = stmt.trim();
    String upper = trimmed.toUpperCase();

    // 1. SHOW DATABASES / SHOW SCHEMAS
    if (upper == 'SHOW DATABASES' || upper == 'SHOW SCHEMAS') {
      return "__INTERNAL_SHOW_DATABASES__";
    }

    // 2. USE <database>
    if (upper.startsWith('USE ')) {
      final dbName = trimmed.substring(4).trim().replaceAll('`', '');
      return "__INTERNAL_USE_DB__:$dbName";
    }

    // 3. SHOW TABLES / SHOW FULL TABLES
    if (upper == 'SHOW TABLES' || upper == 'SHOW FULL TABLES') {
      return "SELECT name AS Tables_in_$_activeDbName, type AS Table_type "
          "FROM sqlite_master WHERE type IN ('table', 'view') AND name NOT LIKE 'sqlite_%' ORDER BY name;";
    }

    // 4. DESCRIBE <table> / DESC <table> / EXPLAIN <table> / SHOW COLUMNS FROM <table>
    final descMatch = RegExp(r'^(DESCRIBE|DESC|EXPLAIN)\s+`?([a-zA-Z0-9_]+)`?$', caseSensitive: false).firstMatch(trimmed);
    if (descMatch != null) {
      final table = descMatch.group(2)!;
      return "PRAGMA table_info($table);";
    }
    final showColsMatch = RegExp(r'^SHOW\s+(FULL\s+)?COLUMNS\s+FROM\s+`?([a-zA-Z0-9_]+)`?$', caseSensitive: false).firstMatch(trimmed);
    if (showColsMatch != null) {
      final table = showColsMatch.group(2)!;
      return "PRAGMA table_info($table);";
    }

    // 5. SHOW CREATE TABLE <table>
    final showCreateMatch = RegExp(r'^SHOW\s+CREATE\s+TABLE\s+`?([a-zA-Z0-9_]+)`?$', caseSensitive: false).firstMatch(trimmed);
    if (showCreateMatch != null) {
      final table = showCreateMatch.group(1)!;
      return "SELECT name AS 'Table', sql AS 'Create Table' FROM sqlite_master WHERE type='table' AND name='$table';";
    }

    // 6. SHOW INDEX / SHOW INDEXES FROM <table>
    final showIdxMatch = RegExp(r'^SHOW\s+(INDEX|INDEXES|KEYS)\s+FROM\s+`?([a-zA-Z0-9_]+)`?$', caseSensitive: false).firstMatch(trimmed);
    if (showIdxMatch != null) {
      final table = showIdxMatch.group(2)!;
      return "PRAGMA index_list($table);";
    }

    // 7. TRUNCATE TABLE <table> -> DELETE FROM <table>
    final truncMatch = RegExp(r'^TRUNCATE\s+(TABLE\s+)?`?([a-zA-Z0-9_]+)`?$', caseSensitive: false).firstMatch(trimmed);
    if (truncMatch != null) {
      final table = truncMatch.group(2)!;
      return "DELETE FROM $table;";
    }

    // 8. RENAME TABLE <old> TO <new> -> ALTER TABLE <old> RENAME TO <new>
    final renameMatch = RegExp(r'^RENAME\s+TABLE\s+`?([a-zA-Z0-9_]+)`?\s+TO\s+`?([a-zA-Z0-9_]+)`?$', caseSensitive: false).firstMatch(trimmed);
    if (renameMatch != null) {
      return "ALTER TABLE ${renameMatch.group(1)} RENAME TO ${renameMatch.group(2)};";
    }

    // 9. Normalize MySQL CREATE TABLE types & AUTO_INCREMENT to SQLite equivalents
    String normalized = trimmed;
    if (upper.startsWith('CREATE TABLE')) {
      normalized = normalized.replaceAll(
        RegExp(r'\bINT\s+PRIMARY\s+KEY\s+AUTO_INCREMENT\b', caseSensitive: false),
        'INTEGER PRIMARY KEY AUTOINCREMENT',
      );
      normalized = normalized.replaceAll(
        RegExp(r'\bINTEGER\s+PRIMARY\s+KEY\s+AUTO_INCREMENT\b', caseSensitive: false),
        'INTEGER PRIMARY KEY AUTOINCREMENT',
      );
      normalized = normalized.replaceAll(
        RegExp(r'\bAUTO_INCREMENT\b', caseSensitive: false),
        'AUTOINCREMENT',
      );
      normalized = normalized.replaceAll(
        RegExp(r'\bVARCHAR\s*\(\d+\)', caseSensitive: false),
        'TEXT',
      );
      normalized = normalized.replaceAll(
        RegExp(r'\bCHAR\s*\(\d+\)', caseSensitive: false),
        'TEXT',
      );
      normalized = normalized.replaceAll(
        RegExp(r'\b(DOUBLE|FLOAT|DECIMAL\s*\([^)]+\))\b', caseSensitive: false),
        'REAL',
      );
      normalized = normalized.replaceAll(
        RegExp(r'\b(TINYINT|SMALLINT|MEDIUMINT|BIGINT)\b', caseSensitive: false),
        'INTEGER',
      );
      normalized = normalized.replaceAll(
        RegExp(r'\b(DATETIME|TIMESTAMP)\b', caseSensitive: false),
        'TEXT',
      );
      normalized = normalized.replaceAll(
        RegExp(r'\bENGINE\s*=\s*\w+', caseSensitive: false),
        '',
      );
      normalized = normalized.replaceAll(
        RegExp(r'\bDEFAULT\s+CHARSET\s*=\s*\w+', caseSensitive: false),
        '',
      );
    }

    // 10. MySQL string functions -> SQLite equivalents
    normalized = normalized.replaceAll(RegExp(r'\bNOW\s*\(\s*\)', caseSensitive: false), "datetime('now')");
    normalized = normalized.replaceAll(RegExp(r'\bCURDATE\s*\(\s*\)', caseSensitive: false), "date('now')");
    normalized = normalized.replaceAll(RegExp(r'\bIFNULL\s*\(', caseSensitive: false), 'COALESCE(');

    return normalized;
  }

  /// Splits SQL script safely by semicolons outside single/double quotes
  List<String> _splitSqlStatements(String script) {
    final List<String> statements = [];
    final StringBuffer current = StringBuffer();
    bool inSingleQuote = false;
    bool inDoubleQuote = false;

    for (int i = 0; i < script.length; i++) {
      final char = script[i];
      if (char == "'" && !inDoubleQuote) {
        inSingleQuote = !inSingleQuote;
      } else if (char == '"' && !inSingleQuote) {
        inDoubleQuote = !inDoubleQuote;
      }

      if (char == ';' && !inSingleQuote && !inDoubleQuote) {
        final stmt = current.toString().trim();
        if (stmt.isNotEmpty) statements.add(stmt);
        current.clear();
      } else {
        current.write(char);
      }
    }
    final trailing = current.toString().trim();
    if (trailing.isNotEmpty) statements.add(trailing);
    return statements;
  }

  Future<void> _runSqlScript([String? overrideSql]) async {
    if (_db == null) return;
    final rawText = (overrideSql ?? _editorController.text).trim();
    if (rawText.isEmpty) return;

    final statements = _splitSqlStatements(rawText);
    List<Map<String, dynamic>> latestTableOutput = [];
    List<String> logs = [];

    try {
      for (final rawStmt in statements) {
        final translated = _translateMySqlToSqlite(rawStmt);

        if (translated == '__INTERNAL_SHOW_DATABASES__') {
          final dbDir = Directory(await getDatabasesPath());
          final files = dbDir
              .listSync()
              .whereType<File>()
              .where((f) => f.path.endsWith('.db'))
              .map((f) => {'Database': p.basenameWithoutExtension(f.path)})
              .toList();
          latestTableOutput = files;
          logs.add('OK: ${files.length} database(s) listed.');
          continue;
        }

        if (translated.startsWith('__INTERNAL_USE_DB__:')) {
          final targetDb = translated.split(':')[1];
          await _switchDatabase(targetDb);
          logs.add('OK: Switched to database `$targetDb`.');
          continue;
        }

        final upper = translated.toUpperCase();
        if (upper.startsWith('SELECT') ||
            upper.startsWith('PRAGMA') ||
            upper.startsWith('EXPLAIN') ||
            upper.startsWith('WITH')) {
          final rows = await _db!.rawQuery(translated);
          latestTableOutput = rows;
          logs.add('OK: Returned ${rows.length} row(s) for `${rawStmt.split('\n').first}`');
        } else {
          await _db!.execute(translated);
          logs.add('OK: Executed `${rawStmt.split('\n').first}`');
        }
      }

      setState(() {
        _resultRows = latestTableOutput;
        _executionLogs = logs;
        _hasError = false;
        _statusBanner = latestTableOutput.isNotEmpty
            ? 'Success • ${latestTableOutput.length} row(s) displayed below'
            : 'Success • ${logs.length} command(s) executed';
      });
    } catch (e) {
      setState(() {
        _hasError = true;
        _executionLogs = [...logs, 'ERROR: $e'];
        _statusBanner = 'SQL Error: $e';
      });
    }
  }

  // ===========================================================================
  // IMPORT & UPLOAD (CSV, SQL, DB, DBM, TP, SQLITE)
  // ===========================================================================
  Future<void> _importAndUploadFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.any);
      if (result == null || result.files.single.path == null) return;

      final file = File(result.files.single.path!);
      final ext = p.extension(file.path).toLowerCase();

      if (ext == '.csv') {
        await _importCsvFile(file);
      } else if (ext == '.sql') {
        final sqlText = await file.readAsString();
        _editorController.text = sqlText;
        await _runSqlScript(sqlText);
      } else if (ext == '.db' || ext == '.sqlite' || ext == '.dbm' || ext == '.tp') {
        await _db?.close();
        await file.copy(_dbFilePath);
        _db = await openDatabase(_dbFilePath, version: 1);
        _editorController.text = 'SHOW TABLES;';
        await _runSqlScript('SHOW TABLES;');
        setState(() {
          _hasError = false;
          _statusBanner = 'Loaded database file: ${p.basename(file.path)}';
        });
      } else {
        // Fallback: try reading as SQL script
        final content = await file.readAsString();
        _editorController.text = content;
        await _runSqlScript(content);
      }
    } catch (e) {
      setState(() {
        _hasError = true;
        _statusBanner = 'Import Error: $e';
      });
    }
  }

  Future<void> _importCsvFile(File file) async {
    final content = await file.readAsString();
    final rows = const CsvToListConverter().convert(content);
    if (rows.isEmpty) return;

    final tableName = p
        .basenameWithoutExtension(file.path)
        .replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_');
    final headers = rows.first
        .map((h) => h.toString().trim().replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_'))
        .toList();

    final colDefs = headers.map((h) => '"$h" TEXT').join(', ');
    await _db!.execute('CREATE TABLE IF NOT EXISTS "$tableName" ($colDefs);');

    final batch = _db!.batch();
    for (int i = 1; i < rows.length; i++) {
      final rowValues = List<String>.generate(
        headers.length,
        (idx) => idx < rows[i].length ? rows[i][idx].toString() : '',
      );
      final placeholders = List.filled(headers.length, '?').join(', ');
      batch.rawInsert(
        'INSERT INTO "$tableName" (${headers.map((h) => '"$h"').join(', ')}) VALUES ($placeholders)',
        rowValues,
      );
    }
    await batch.commit(noResult: true);

    final query = 'DESCRIBE $tableName;\nSELECT * FROM "$tableName";';
    _editorController.text = query;
    await _runSqlScript(query);
  }

  // ===========================================================================
  // EXPORT (CSV, SQL, DB, DBM, TP)
  // ===========================================================================
  Future<void> _exportData(String format) async {
    try {
      final tempDir = await getTemporaryDirectory();
      late File outFile;

      if (format == 'csv') {
        if (_resultRows.isEmpty) {
          setState(() {
            _hasError = true;
            _statusBanner = 'Execute a SELECT or DESCRIBE query first to export CSV.';
          });
          return;
        }
        final headers = _resultRows.first.keys.toList();
        final data = [
          headers,
          ..._resultRows.map((r) => headers.map((h) => r[h]).toList()),
        ];
        outFile = File(p.join(tempDir.path, '${_activeDbName}_output.csv'));
        await outFile.writeAsString(const ListToCsvConverter().convert(data));
      } else if (format == 'sql') {
        outFile = File(p.join(tempDir.path, '${_activeDbName}_script.sql'));
        await outFile.writeAsString(_editorController.text);
      } else {
        outFile = File(p.join(tempDir.path, '$_activeDbName.$format'));
        await File(_dbFilePath).copy(outFile.path);
      }

      await Share.shareXFiles([XFile(outFile.path)], text: 'Exported $format file');
    } catch (e) {
      setState(() {
        _hasError = true;
        _statusBanner = 'Export Error: $e';
      });
    }
  }

  // ===========================================================================
  // SINGLE-WINDOW SPLIT SCREEN UI (EDITOR TOP + OUTPUT BOTTOM)
  // ===========================================================================
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('MySQL Mobile Workbench', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            Text('DB: $_activeDbName', style: const TextStyle(fontSize: 11, color: Color(0xFF00E676))),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.upload_file, color: Colors.amberAccent),
            tooltip: 'Import / Upload CSV, SQL, DB, DBM, TP',
            onPressed: _importAndUploadFile,
          ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.ios_share, color: Colors.lightBlueAccent),
            tooltip: 'Export Files',
            onSelected: _exportData,
            itemBuilder: (ctx) => const [
              PopupMenuItem(value: 'csv', child: Text('Export Output Table (.csv)')),
              PopupMenuItem(value: 'sql', child: Text('Export SQL Script (.sql)')),
              PopupMenuItem(value: 'db', child: Text('Export Database (.db)')),
              PopupMenuItem(value: 'dbm', child: Text('Export Database (.dbm)')),
              PopupMenuItem(value: 'tp', child: Text('Export Database (.tp)')),
            ],
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final totalHeight = constraints.maxHeight;
          final editorHeight = (totalHeight * _splitRatio).clamp(150.0, totalHeight - 170.0);

          return Column(
            children: [
              // Quick MySQL Command Bar
              SizedBox(
                height: 38,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  children: [
                    'SHOW DATABASES;',
                    'SHOW TABLES;',
                    'DESCRIBE ',
                    'SELECT * FROM ',
                    'CREATE TABLE ',
                    'INSERT INTO ',
                    'UPDATE ',
                    'DELETE FROM ',
                    'ALTER TABLE ',
                    'DROP TABLE ',
                    'TRUNCATE TABLE ',
                  ].map((snippet) {
                    return Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ActionChip(
                        visualDensity: VisualDensity.compact,
                        label: Text(snippet, style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
                        backgroundColor: const Color(0xFF1F242D),
                        onPressed: () {
                          _editorController.text += snippet;
                          _editorController.selection = TextSelection.fromPosition(
                            TextPosition(offset: _editorController.text.length),
                          );
                        },
                      ),
                    );
                  }).toList(),
                ),
              ),

              // TOP HALF: SQL EDITOR IN SAME WINDOW
              SizedBox(
                height: editorHeight - 38,
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF161920),
                    border: Border.all(color: Colors.white24),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Column(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _editorController,
                          maxLines: null,
                          expands: true,
                          autocorrect: false,
                          enableSuggestions: false,
                          style: const TextStyle(fontFamily: 'monospace', fontSize: 13.5, color: Colors.white),
                          decoration: const InputDecoration(
                            hintText: 'Enter MySQL commands (UPPERCASE or lowercase)...',
                            contentPadding: EdgeInsets.all(10),
                            border: InputBorder.none,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        decoration: const BoxDecoration(
                          color: Color(0xFF1E222B),
                          borderRadius: BorderRadius.vertical(bottom: Radius.circular(8)),
                        ),
                        child: Row(
                          children: [
                            TextButton.icon(
                              onPressed: () => _editorController.clear(),
                              icon: const Icon(Icons.delete_outline, size: 16, color: Colors.redAccent),
                              label: const Text('Clear', style: TextStyle(color: Colors.redAccent, fontSize: 12)),
                            ),
                            const Spacer(),
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: const Color(0xFF00E676),
                                foregroundColor: Colors.black,
                                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                              ),
                              onPressed: () => _runSqlScript(),
                              icon: const Icon(Icons.play_arrow, size: 18),
                              label: const Text('RUN SQL', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // DRAGGABLE SPLIT DIVIDER + STATUS BAR
              GestureDetector(
                onVerticalDragUpdate: (details) {
                  setState(() {
                    _splitRatio = ((editorHeight + details.delta.dy) / totalHeight).clamp(0.28, 0.72);
                  });
                },
                child: Container(
                  width: double.infinity,
                  margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: _hasError ? Colors.red.withOpacity(0.2) : const Color(0xFF1B2622),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: _hasError ? Colors.redAccent.withOpacity(0.4) : Colors.white12),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          _statusBanner,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontFamily: 'monospace',
                            color: _hasError ? Colors.redAccent : const Color(0xFF00E676),
                          ),
                        ),
                      ),
                      const Icon(Icons.drag_handle, size: 16, color: Colors.white54),
                    ],
                  ),
                ),
              ),

              // BOTTOM HALF: LIVE OUTPUT & DATA TABLE IN SAME WINDOW
              Expanded(
                child: Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF14171D),
                    border: Border.all(color: Colors.white24),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: _resultRows.isNotEmpty
                      ? SingleChildScrollView(
                          scrollDirection: Axis.vertical,
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: DataTable(
                              headingRowHeight: 36,
                              dataRowMinHeight: 32,
                              dataRowMaxHeight: 40,
                              headingRowColor: WidgetStateProperty.all(const Color(0xFF222732)),
                              columns: _resultRows.first.keys
                                  .map((k) => DataColumn(
                                        label: Text(
                                          k,
                                          style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            fontSize: 12,
                                            color: Color(0xFF00E676),
                                          ),
                                        ),
                                      ))
                                  .toList(),
                              rows: _resultRows
                                  .map(
                                    (row) => DataRow(
                                      cells: row.values
                                          .map(
                                            (v) => DataCell(
                                              Text(
                                                v?.toString() ?? 'NULL',
                                                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                                              ),
                                            ),
                                          )
                                          .toList(),
                                    ),
                                  )
                                  .toList(),
                            ),
                          ),
                        )
                      : ListView.builder(
                          padding: const EdgeInsets.all(10),
                          itemCount: _executionLogs.isEmpty ? 1 : _executionLogs.length,
                          itemBuilder: (ctx, idx) {
                            if (_executionLogs.isEmpty) {
                              return const Text(
                                'Output Window Ready.\n• Run SELECT, SHOW TABLES, SHOW DATABASES, or DESCRIBE <table> to inspect tables.\n• Tap the Upload icon above to import CSV, SQL, or DB files.',
                                style: TextStyle(color: Colors.white54, fontSize: 12.5, height: 1.5),
                              );
                            }
                            final line = _executionLogs[idx];
                            return Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Text(
                                line,
                                style: TextStyle(
                                  fontFamily: 'monospace',
                                  fontSize: 12,
                                  color: line.startsWith('ERROR') ? Colors.redAccent : Colors.white70,
                                ),
                              ),
                            );
                          },
                        ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
