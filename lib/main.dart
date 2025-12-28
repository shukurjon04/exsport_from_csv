import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:csv/csv.dart';
import 'package:excel/excel.dart' hide Border;
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import 'dart:io';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CSV/Excel Import',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        primarySwatch: Colors.blue,
        useMaterial3: true,
      ),
      home: const ImportScreen(),
    );
  }
}

class ImportScreen extends StatefulWidget {
  const ImportScreen({Key? key}) : super(key: key);

  @override
  State<ImportScreen> createState() => _ImportScreenState();
}

class _ImportScreenState extends State<ImportScreen> {
  Database? _database;
  List<Map<String, dynamic>> _tableData = [];
  List<String> _columnNames = [];
  bool _isLoading = false;
  String _statusMessage = '';
  String _tableName = 'imported_data';
  String? _errorDetails;

  Future<void> _pickAndImportFile() async {
    try {
      setState(() {
        _isLoading = true;
        _statusMessage = 'Fayl tanlanmoqda...';
        _errorDetails = null;
      });

      FilePickerResult? result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['csv', 'xlsx', 'xls'],
      );

      if (result != null && result.files.single.path != null) {
        final file = File(result.files.single.path!);
        final extension = result.files.single.extension?.toLowerCase();

        print('Fayl topildi: ${file.path}');
        print('Fayl hajmi: ${file.lengthSync()} bytes');

        if (extension == 'csv') {
          await _importCSV(file);
        } else if (extension == 'xlsx' || extension == 'xls') {
          await _importExcel(file);
        } else {
          throw Exception('Noto\'g\'ri fayl turi: $extension');
        }
      } else {
        setState(() {
          _statusMessage = 'Fayl tanlanmadi';
          _isLoading = false;
        });
      }
    } catch (e, stackTrace) {
      print('Xatolik: $e');
      print('Stack trace: $stackTrace');
      setState(() {
        _statusMessage = 'Xatolik yuz berdi';
        _errorDetails = e.toString();
        _isLoading = false;
      });
    }
  }

  Future<void> _importCSV(File file) async {
    try {
      setState(() {
        _statusMessage = 'CSV fayl o\'qilmoqda...';
      });

      final input = await file.readAsString();
      print('CSV fayl o\'qildi, uzunlik: ${input.length}');

      if (input.isEmpty) {
        throw Exception('Fayl bo\'sh');
      }

      // Turli CSV formatlarini sinab ko'rish
      List<List<dynamic>> rows = [];

      try {
        // Standart CSV
        rows = const CsvToListConverter().convert(input);
      } catch (e) {
        print('Standart CSV format ishlamadi: $e');
        // Boshqa separator bilan sinab ko'rish
        try {
          rows = const CsvToListConverter(fieldDelimiter: ';').convert(input);
        } catch (e2) {
          print('Semicolon delimiter ishlamadi: $e2');
          throw Exception('CSV formatini o\'qib bo\'lmadi');
        }
      }

      print('CSV qatorlar soni: ${rows.length}');
      if (rows.isNotEmpty) {
        print('Birinchi qator: ${rows[0]}');
      }

      if (rows.isEmpty) {
        throw Exception('Fayl bo\'sh yoki noto\'g\'ri formatda');
      }

      await _createDatabaseFromData(rows);

      setState(() {
        _statusMessage = '${rows.length - 1} ta yozuv import qilindi!';
        _isLoading = false;
      });
    } catch (e, stackTrace) {
      print('CSV import xatolik: $e');
      print('Stack trace: $stackTrace');
      setState(() {
        _statusMessage = 'CSV import xatolik';
        _errorDetails = e.toString();
        _isLoading = false;
      });
    }
  }

  Future<void> _importExcel(File file) async {
    try {
      setState(() {
        _statusMessage = 'Excel fayl o\'qilmoqda...';
      });

      final bytes = await file.readAsBytes();
      print('Excel fayl o\'qildi, hajm: ${bytes.length} bytes');

      final excel = Excel.decodeBytes(bytes);
      print('Excel tables: ${excel.tables.keys}');

      List<List<dynamic>> rows = [];

      for (var tableName in excel.tables.keys) {
        print('Sheet: $tableName');
        final sheet = excel.tables[tableName];
        if (sheet != null) {
          print('Sheet qatorlar soni: ${sheet.rows.length}');

          for (var row in sheet.rows) {
            final rowData = row.map((cell) {
              if (cell == null || cell.value == null) return '';

              // Cell qiymatini to'g'ri formatga keltirish
              final value = cell.value;
              if (value is SharedString) {
                return value.toString();
              } else if (value is TextCellValue) {
                return value.value;
              } else if (value is IntCellValue) {
                return value.value.toString();
              } else if (value is DoubleCellValue) {
                return value.value.toString();
              } else if (value is DateCellValue) {
                return value.toString();
              } else if (value is BoolCellValue) {
                return value.value.toString();
              }
              return value.toString();
            }).toList();

            // Bo'sh qatorlarni o'tkazib yuborish
            if (rowData.any((cell) => cell.toString().trim().isNotEmpty)) {
              rows.add(rowData);
              if (rows.length <= 3) {
                print('Qator ${rows.length}: $rowData');
              }
            }
          }
          break; // Faqat birinchi sheet
        }
      }

      print('Jami saqlangan qatorlar: ${rows.length}');

      if (rows.isEmpty) {
        throw Exception('Excel fayl bo\'sh');
      }

      await _createDatabaseFromData(rows);

      setState(() {
        _statusMessage = '${rows.length - 1} ta yozuv import qilindi!';
        _isLoading = false;
      });
    } catch (e, stackTrace) {
      print('Excel import xatolik: $e');
      print('Stack trace: $stackTrace');
      setState(() {
        _statusMessage = 'Excel import xatolik';
        _errorDetails = e.toString();
        _isLoading = false;
      });
    }
  }

  Future<void> _createDatabaseFromData(List<List<dynamic>> rows) async {
    if (rows.isEmpty) {
      throw Exception('Ma\'lumot topilmadi');
    }

    print('Database yaratish boshlandi...');

    // Eski bazani o'chirish
    if (_database != null) {
      await _database!.close();
    }

    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'imported_data.db');

    await deleteDatabase(path);

    // Birinchi qator - ustun nomlari
    final headers = rows[0].asMap().entries.map((entry) {
      final value = entry.value.toString().trim();
      if (value.isEmpty) {
        return 'ustun_${entry.key + 1}';
      }
      return _sanitizeColumnName(value);
    }).toList();

    print('Ustunlar: $headers');
    _columnNames = headers;

    // Yangi baza yaratish
    _database = await openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        final columns = headers.map((name) => '$name TEXT').join(', ');

        final createTableSQL = '''
          CREATE TABLE $_tableName (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            $columns
          )
        ''';

        print('SQL: $createTableSQL');
        await db.execute(createTableSQL);
      },
    );

    print('Database yaratildi');

    // Ma'lumotlarni kiritish
    final batch = _database!.batch();
    int addedRows = 0;

    for (int i = 1; i < rows.length; i++) {
      final row = rows[i];
      final rowData = <String, dynamic>{};

      for (int j = 0; j < headers.length; j++) {
        if (j < row.length) {
          rowData[headers[j]] = row[j].toString();
        } else {
          rowData[headers[j]] = '';
        }
      }

      batch.insert(_tableName, rowData);
      addedRows++;
    }

    await batch.commit(noResult: true);
    print('$addedRows ta qator qo\'shildi');

    await _loadDataFromDatabase();
  }

  String _sanitizeColumnName(String name) {
    String sanitized = name
        .replaceAll(RegExp(r'[^a-zA-Z0-9_]'), '_')
        .replaceAll(RegExp(r'_+'), '_');

    if (RegExp(r'^[0-9]').hasMatch(sanitized)) {
      sanitized = 'col_$sanitized';
    }

    if (sanitized.isEmpty) {
      sanitized = 'ustun';
    }

    return sanitized;
  }

  Future<void> _loadDataFromDatabase() async {
    if (_database == null) return;

    try {
      final data = await _database!.query(_tableName, orderBy: 'id ASC');
      print('Bazadan yuklandi: ${data.length} ta yozuv');

      setState(() {
        _tableData = data;
      });
    } catch (e) {
      print('Bazadan yuklashda xatolik: $e');
    }
  }

  Future<void> _clearDatabase() async {
    if (_database == null) return;

    await _database!.delete(_tableName);
    await _loadDataFromDatabase();

    setState(() {
      _statusMessage = 'Ma\'lumotlar tozalandi';
      _errorDetails = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        title: const Text('CSV/Excel Import'),
        elevation: 0,
        actions: [
          if (_tableData.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.delete_sweep),
              onPressed: () {
                showDialog(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: const Text('Tasdiqlash'),
                    content: const Text('Barcha ma\'lumotlarni o\'chirmoqchimisiz?'),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('Yo\'q'),
                      ),
                      TextButton(
                        onPressed: () {
                          Navigator.pop(context);
                          _clearDatabase();
                        },
                        child: const Text('Ha'),
                      ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
      body: Column(
        children: [
          Container(
            color: Colors.white,
            padding: const EdgeInsets.all(16.0),
            child: Column(
              children: [
                ElevatedButton.icon(
                  onPressed: _isLoading ? null : _pickAndImportFile,
                  icon: const Icon(Icons.upload_file),
                  label: const Text('Fayl yuklash'),
                  style: ElevatedButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (_isLoading)
                  const LinearProgressIndicator()
                else if (_statusMessage.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _errorDetails != null ? Colors.red.shade50 : Colors.blue.shade50,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: _errorDetails != null ? Colors.red.shade200 : Colors.blue.shade200,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              _errorDetails != null ? Icons.error_outline : Icons.info_outline,
                              color: _errorDetails != null ? Colors.red.shade700 : Colors.blue.shade700,
                              size: 20,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _statusMessage,
                                style: TextStyle(
                                  color: _errorDetails != null ? Colors.red.shade900 : Colors.blue.shade900,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (_errorDetails != null) ...[
                          const SizedBox(height: 8),
                          Text(
                            'Xatolik tafsiloti: $_errorDetails',
                            style: TextStyle(
                              color: Colors.red.shade700,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),

          if (_tableData.isNotEmpty)
            Container(
              color: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.table_chart, size: 20, color: Colors.grey[600]),
                  const SizedBox(width: 8),
                  Text(
                    'Jami ${_tableData.length} ta yozuv',
                    style: TextStyle(
                      fontSize: 14,
                      color: Colors.grey[700],
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ),

          const SizedBox(height: 8),

          Expanded(
            child: _tableData.isEmpty
                ? Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.folder_open,
                    size: 80,
                    color: Colors.grey[400],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Hozircha ma\'lumot yo\'q',
                    style: TextStyle(
                      fontSize: 18,
                      color: Colors.grey[600],
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'CSV yoki Excel fayl yuklang',
                    style: TextStyle(
                      fontSize: 14,
                      color: Colors.grey[500],
                    ),
                  ),
                ],
              ),
            )
                : ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              itemCount: _tableData.length,
              itemBuilder: (context, index) {
                final item = _tableData[index];
                return _buildDataCard(item, index);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDataCard(Map<String, dynamic> item, int index) {
    final displayData = Map<String, dynamic>.from(item);
    displayData.remove('id');

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 4,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.blue.shade100,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '№ ${index + 1}',
                    style: TextStyle(
                      color: Colors.blue.shade900,
                      fontWeight: FontWeight.bold,
                      fontSize: 12,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Divider(height: 1),
            const SizedBox(height: 8),

            ...displayData.entries.map((entry) {
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 2,
                      child: Text(
                        entry.key,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: Colors.grey[700],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      flex: 3,
                      child: Text(
                        entry.value?.toString() ?? '',
                        style: const TextStyle(
                          fontSize: 14,
                          color: Colors.black87,
                        ),
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _database?.close();
    super.dispose();
  }
}