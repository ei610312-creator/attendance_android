import 'dart:convert';
import 'dart:io';

import 'package:excel/excel.dart';
import 'package:flutter/material.dart';
import 'package:local_auth/local_auth.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  runApp(const AttendanceAndroidApp());
}

class AttendanceAndroidApp extends StatelessWidget {
  const AttendanceAndroidApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'حضور وانصراف بالبصمة',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1E3A8A)),
        useMaterial3: true,
      ),
      home: const AttendanceHomePage(),
    );
  }
}

class AttendanceHomePage extends StatefulWidget {
  const AttendanceHomePage({super.key});

  @override
  State<AttendanceHomePage> createState() => _AttendanceHomePageState();
}

class _AttendanceHomePageState extends State<AttendanceHomePage> {
  final LocalAuthentication _auth = LocalAuthentication();
  final TextEditingController _idController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();

  String _shiftType = 'REGULAR';
  String _statusMessage = 'جاهز لتسجيل الحضور أو الانصراف بالبصمة';
  Color _statusColor = const Color(0xFF1E3A8A);
  bool _isBusy = false;

  List> _records = [];

  @override
  void initState() {
    super.initState();
    _loadRecords();
  }

  Future<void> _loadRecords() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('attendance_records_android');
    if (raw != null) {
      final List decoded = jsonDecode(raw);
      setState(() {
        _records = decoded.map((e) => Map<String, dynamic>.from(e)).toList();
      });
    }
  }

  Future<void> _saveRecords() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('attendance_records_android', jsonEncode(_records));
  }

  String _fmtTime(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }

  String _fmtDate(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  double _minsToHours(int mins) {
    if (mins <= 0) return 0.0;
    return double.parse((mins / 60.0).toStringAsFixed(2));
  }

  Future<bool> _authenticateFingerprint() async {
    final canCheck = await _auth.canCheckBiometrics;
    final supported = await _auth.isDeviceSupported();
    if (!canCheck || !supported) {
      throw Exception('الجهاز لا يدعم البصمة أو لم يتم إعداد بصمة على الهاتف');
    }

    return await _auth.authenticate(
      localizedReason: 'ضع إصبعك على مستشعر البصمة لتأكيد التسجيل',
      options: const AuthenticationOptions(
        biometricOnly: true,
        stickyAuth: true,
        useErrorDialogs: true,
      ),
    );
  }

  Future<void> _onPunch(String punchType) async {
    if (_isBusy) return;

    final userId = _idController.text.trim();
    final userName = _nameController.text.trim();

    if (userId.isEmpty || userName.isEmpty) {
      setState(() {
        _statusMessage = 'يرجى إدخال الكود/الرقم القومي والاسم أولًا';
        _statusColor = Colors.red.shade700;
      });
      return;
    }

    setState(() {
      _isBusy = true;
      _statusMessage = 'بانتظار التحقق بالبصمة...';
      _statusColor = const Color(0xFF1E3A8A);
    });

    try {
      final ok = await _authenticateFingerprint();
      if (!ok) {
        setState(() {
          _statusMessage = 'تم إلغاء أو رفض البصمة';
          _statusColor = Colors.red.shade700;
        });
        return;
      }

      final now = DateTime.now();
      final todayStr = _fmtDate(now);
      final timeStr = _fmtTime(now);

      final shiftStart = DateTime(now.year, now.month, now.day, 9, 0);
      final graceLimit = DateTime(now.year, now.month, now.day, 9, 15);
      final shiftEnd = DateTime(now.year, now.month, now.day, 17, 0);
      final eveningStart = DateTime(now.year, now.month, now.day, 20, 0);

      final idx = _records.indexWhere(
        (r) => r['userId'] == userId && r['date'] == todayStr,
      );

      if (punchType == 'IN') {
        if (idx != -1 && _records[idx]['actualIn'] != '-') {
          setState(() {
            _statusMessage = 'تم تسجيل حضور هذا المستخدم اليوم بالفعل';
            _statusColor = Colors.red.shade700;
          });
          return;
        }

        final lateMins = (_shiftType == 'REGULAR' && now.isAfter(graceLimit))
            ? now.difference(shiftStart).inMinutes
            : 0;
        final lateHours = _minsToHours(lateMins);
        final status = lateHours > 0
            ? 'متأخر'
            : (_shiftType == 'EVENING' ? 'سهرة' : 'في الموعد');

        final newRecord = {
          'userId': userId,
          'userName': userName,
          'date': todayStr,
          'shiftType': _shiftType,
          'actualIn': timeStr,
          'lateHours': lateHours,
          'actualOut': '-',
          'earlyHours': 0.0,
          'overtimeHours': 0.0,
          'nightHours': 0.0,
          'status': status,
        };

        if (idx == -1) {
          _records.insert(0, newRecord);
        } else {
          _records[idx] = {
            ..._records[idx],
            ...newRecord,
          };
        }

        await _saveRecords();
        setState(() {
          _statusMessage =
              'تم تسجيل الحضور بالبصمة الساعة $timeStr${lateHours > 0 ? ' | تأخير: $lateHours ساعة' : ''}';
          _statusColor = Colors.green.shade800;
        });
      } else {
        if (idx == -1 || _records[idx]['actualIn'] == '-') {
          setState(() {
            _statusMessage = 'يجب تسجيل الحضور أولًا قبل تسجيل الانصراف';
            _statusColor = Colors.red.shade700;
          });
          return;
        }
        if (_records[idx]['actualOut'] != '-') {
          setState(() {
            _statusMessage = 'تم تسجيل انصراف هذا المستخدم اليوم بالفعل';
            _statusColor = Colors.red.shade700;
          });
          return;
        }

        final currentShift = _records[idx]['shiftType'] ?? _shiftType;
        final earlyMins = (currentShift == 'REGULAR' && now.isBefore(shiftEnd))
            ? shiftEnd.difference(now).inMinutes
            : 0;
        final overtimeMins = now.isAfter(shiftEnd)
            ? now.difference(shiftEnd).inMinutes
            : 0;
        final nightBase = currentShift == 'EVENING' ? shiftEnd : eveningStart;
        final nightMins =
            (currentShift == 'EVENING' || now.isAfter(eveningStart)) &&
                    now.isAfter(nightBase)
                ? now.difference(nightBase).inMinutes
                : 0;

        final earlyHours = _minsToHours(earlyMins);
        final overtimeHours = _minsToHours(overtimeMins);
        final nightHours = _minsToHours(nightMins);

        String status = _records[idx]['status'] ?? 'في الموعد';
        if (earlyHours > 0 && status == 'في الموعد') {
          status = 'انصراف مبكر';
        } else if (nightHours > 0) {
          status = 'سهرة';
        } else if (overtimeHours > 0 && status == 'في الموعد') {
          status = 'إضافي';
        }

        _records[idx]['actualOut'] = timeStr;
        _records[idx]['earlyHours'] = earlyHours;
        _records[idx]['overtimeHours'] = overtimeHours;
        _records[idx]['nightHours'] = nightHours;
        _records[idx]['status'] = status;

        await _saveRecords();
        setState(() {
          _statusMessage =
              'تم تسجيل الانصراف بالبصمة الساعة $timeStr | إضافي: $overtimeHours س | سهرة: $nightHours س | مبكر: $earlyHours س';
          _statusColor = Colors.green.shade800;
        });
      }
    } catch (e) {
      setState(() {
        _statusMessage = e.toString().replaceFirst('Exception: ', '');
        _statusColor = Colors.red.shade700;
      });
    } finally {
      setState(() {
        _isBusy = false;
      });
    }
  }

  Future<void> _exportToExcel() async {
    if (_records.isEmpty) {
      setState(() {
        _statusMessage = 'لا توجد سجلات لتصديرها إلى Excel';
        _statusColor = Colors.red.shade700;
      });
      return;
    }

    final excel = Excel.createExcel();
    final Sheet sheet = excel['تقرير الحضور والسهرات'];
    excel.delete('Sheet1');
    sheet.isRTL = true;

    sheet.appendRow([
      TextCellValue(
        'تقرير الحضور والانصراف والسهرات (الدوام الرسمي: 09:00 ص - 05:00 م | كافة المدد بالساعة)',
      ),
    ]);
    sheet.appendRow([
      TextCellValue('الكود'),
      TextCellValue('الاسم'),
      TextCellValue('التاريخ'),
      TextCellValue('الحضور المحدد'),
      TextCellValue('الحضور الفعلي'),
      TextCellValue('التأخير (ساعة)'),
      TextCellValue('الانصراف المحدد'),
      TextCellValue('الانصراف الفعلي'),
      TextCellValue('انصراف مبكر (ساعة)'),
      TextCellValue('وقت إضافي (ساعة)'),
      TextCellValue('السهرة (ساعة)'),
      TextCellValue('الحالة'),
    ]);

    double totLate = 0, totEarly = 0, totOver = 0, totNight = 0;

    for (final r in _records) {
      final late = (r['lateHours'] as num?)?.toDouble() ?? 0.0;
      final early = (r['earlyHours'] as num?)?.toDouble() ?? 0.0;
      final over = (r['overtimeHours'] as num?)?.toDouble() ?? 0.0;
      final night = (r['nightHours'] as num?)?.toDouble() ?? 0.0;

      totLate += late;
      totEarly += early;
      totOver += over;
      totNight += night;

      sheet.appendRow([
        TextCellValue('${r['userId']}'),
        TextCellValue('${r['userName']}'),
        TextCellValue('${r['date']}'),
        TextCellValue('09:00'),
        TextCellValue('${r['actualIn']}'),
        DoubleCellValue(late),
        TextCellValue('17:00'),
        TextCellValue('${r['actualOut']}'),
        DoubleCellValue(early),
        DoubleCellValue(over),
        DoubleCellValue(night),
        TextCellValue('${r['status']}'),
      ]);
    }

    sheet.appendRow([
      TextCellValue(''),
      TextCellValue('الإجمالي العام (ساعة)'),
      TextCellValue(''),
      TextCellValue(''),
      TextCellValue(''),
      DoubleCellValue(double.parse(totLate.toStringAsFixed(2))),
      TextCellValue(''),
      TextCellValue(''),
      DoubleCellValue(double.parse(totEarly.toStringAsFixed(2))),
      DoubleCellValue(double.parse(totOver.toStringAsFixed(2))),
      DoubleCellValue(double.parse(totNight.toStringAsFixed(2))),
      TextCellValue(''),
    ]);

    final bytes = excel.encode();
    if (bytes == null) return;

    final dir = await getTemporaryDirectory();
    final filePath =
        '${dir.path}/Attendance_Report_${_fmtDate(DateTime.now())}.xlsx';
    final file = File(filePath);
    await file.writeAsBytes(bytes, flush: true);

    await Share.shareXFiles(
      [XFile(filePath)],
      text: 'تقرير الحضور والانصراف والسهرات (.xlsx)',
    );
  }

  Future<void> _clearAll() async {
    _records.clear();
    await _saveRecords();
    setState(() {
      _statusMessage = 'تم مسح السجل بنجاح';
      _statusColor = Colors.blueGrey.shade700;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('تطبيق الحضور بالبصمة (أندرويد)'),
          centerTitle: true,
          backgroundColor: const Color(0xFF1E3A8A),
          foregroundColor: Colors.white,
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFDBEAFE),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text(
                  'مواعيد العمل الرسمية: 09:00 ص - 05:00 م (سماح 15 دقيقة)\nالتأخير، الانصراف المبكر، الإضافي، والسهرات محسوبة بالساعة',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _idController,
                decoration: const InputDecoration(
                  labelText: 'الكود / الرقم القومي',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _nameController,
                decoration: const InputDecoration(
                  labelText: 'الاسم بالكامل',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: _shiftType,
                decoration: const InputDecoration(
                  labelText: 'نوع الوردية',
                  border: OutlineInputBorder(),
                ),
                items: const [
                  DropdownMenuItem(
                    value: 'REGULAR',
                    child: Text('دوام رسمي (09:00 ص - 05:00 م)'),
                  ),
                  DropdownMenuItem(
                    value: 'EVENING',
                    child: Text('سهرة / عمل مسائي'),
                  ),
                ],
                onChanged: (val) {
                  if (val != null) setState(() => _shiftType = val);
                },
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _isBusy ? null : () => _onPunch('IN'),
                      icon: const Icon(Icons.fingerprint),
                      label: const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text('حضور (بصمة)'),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.green.shade700,
                        foregroundColor: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      onPressed: _isBusy ? null : () => _onPunch('OUT'),
                      icon: const Icon(Icons.fingerprint),
                      label: const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text('انصراف (بصمة)'),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.blue.shade800,
                        foregroundColor: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _statusColor.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: _statusColor),
                ),
                child: Text(
                  _statusMessage,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: _statusColor,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    flex: 3,
                    child: ElevatedButton.icon(
                      onPressed: _isBusy ? null : _exportToExcel,
                      icon: const Icon(Icons.table_view),
                      label: const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text('تصدير Excel (.xlsx)'),
                      ),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF1E3A8A),
                        foregroundColor: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 1,
                    child: ElevatedButton(
                      onPressed: _isBusy ? null : _clearAll,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.blueGrey,
                        foregroundColor: Colors.white,
                      ),
                      child: const Padding(
                        padding: EdgeInsets.symmetric(vertical: 12),
                        child: Text('مسح'),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              const Text(
                'السجلات المسجلة (بالساعة):',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
              ),
              const SizedBox(height: 8),
              ..._records.map((r) {
                return Card(
                  margin: const EdgeInsets.only(bottom: 10),
                  child: ListTile(
                    title: Text('${r['userName']} (${r['userId']}) - ${r['date']}'),
                    subtitle: Text(
                      'حضور: ${r['actualIn']} | انصراف: ${r['actualOut']}\n'
                      'تأخير: ${r['lateHours']} س | مبكر: ${r['earlyHours']} س | إضافي: ${r['overtimeHours']} س | سهرة: ${r['nightHours']} س',
                    ),
                    trailing: Chip(label: Text('${r['status']}')),
                  ),
                );
              }),
            ],
          ),
        ),
      ),
    );
  }
}
