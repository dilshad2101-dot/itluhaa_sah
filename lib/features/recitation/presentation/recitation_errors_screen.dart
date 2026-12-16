import 'package:flutter/material.dart';

import '../data/recitation_error_store.dart';

class RecitationErrorsScreen extends StatefulWidget {
  const RecitationErrorsScreen({super.key});

  @override
  State<RecitationErrorsScreen> createState() => _RecitationErrorsScreenState();
}

class _RecitationErrorsScreenState extends State<RecitationErrorsScreen> {
  List<RecitationError> _errors = [];
  bool _loading = true;
  bool _showUnreviewedOnly = false;

  @override
  void initState() {
    super.initState();
    _loadErrors();
  }

  String? _loadFailure;

  Future<void> _loadErrors() async {
    try {
      final errors = await RecitationErrorStore.instance.loadAll();
      if (!mounted) return;

      setState(() {
        _errors = errors;
        _loadFailure = null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;

      setState(() {
        _loadFailure = error.toString();
        _loading = false;
      });
    }
  }

  Future<void> _markReviewed(RecitationError error) async {
    await RecitationErrorStore.instance.markReviewed(error.id, !error.reviewed);
    await _loadErrors();
  }

  Future<void> _deleteError(RecitationError error) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('حذف الخطأ'),
        content: const Text('هل تريد حذف هذا الخطأ من سجل المراجعة؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    await RecitationErrorStore.instance.delete(error.id);
    await _loadErrors();
  }

  void _audioUnavailable(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final visibleErrors = _showUnreviewedOnly
        ? _errors.where((error) => !error.reviewed).toList()
        : _errors;

    final reviewedCount = _errors.where((error) => error.reviewed).length;
    final unreviewedCount = _errors.length - reviewedCount;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFFF7F5EF),
        appBar: AppBar(
          title: const Text('أخطائي في التلاوة'),
          centerTitle: true,
          backgroundColor: const Color(0xFFE8F0EC),
          foregroundColor: const Color(0xFF075B4D),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _loadErrors,
                child: ListView(
                  padding: const EdgeInsets.all(14),
                  children: [
                    if (_loadFailure != null)
                      _loadFailureState()
                    else ...[
                    Row(
                      children: [
                        Expanded(
                          child: _summaryCard(
                            'الأخطاء المسجلة',
                            '${_errors.length}',
                            const Color(0xFFB83E38),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _summaryCard(
                            'تمت مراجعتها',
                            '$reviewedCount',
                            const Color(0xFF18784E),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: _summaryCard(
                            'بانتظار المراجعة',
                            '$unreviewedCount',
                            const Color(0xFF96742D),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'سجل الأخطاء',
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF174D3C),
                            ),
                          ),
                        ),
                        FilterChip(
                          selected: _showUnreviewedOnly,
                          label: const Text('غير المراجعة'),
                          onSelected: (value) {
                            setState(() => _showUnreviewedOnly = value);
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    if (visibleErrors.isEmpty)
                      _emptyState()
                    else
                      ...visibleErrors.map(_errorCard),
                    ],
                  ],
                ),
              ),
      ),
    );
  }

  Widget _loadFailureState() {
    return Container(
      margin: const EdgeInsets.only(top: 45),
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE5B7B3)),
      ),
      child: Column(
        children: [
          const Icon(
            Icons.warning_amber_rounded,
            size: 48,
            color: Color(0xFFB83E38),
          ),
          const SizedBox(height: 12),
          const Text(
            'تعذر قراءة سجل أخطاء التلاوة',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.bold,
              color: Color(0xFF174D3C),
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'لم نعرض سجلاً فارغاً حتى لا نخفي بياناتك. حاول إعادة التحميل بعد التحقق من ملف السجل.',
            textAlign: TextAlign.center,
            style: TextStyle(height: 1.5, color: Color(0xFF64736B)),
          ),
          const SizedBox(height: 8),
          Text(
            _loadFailure ?? '',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 11, color: Color(0xFF8A4A43)),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _loadErrors,
            icon: const Icon(Icons.refresh),
            label: const Text('إعادة المحاولة'),
          ),
        ],
      ),
    );
  }

  Widget _summaryCard(String label, String value, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          Text(
            value,
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.bold,
              color: color,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 10, color: Color(0xFF64736B)),
          ),
        ],
      ),
    );
  }

  Widget _emptyState() {
    return Container(
      margin: const EdgeInsets.only(top: 35),
      padding: const EdgeInsets.all(25),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
      ),
      child: const Column(
        children: [
          Icon(Icons.verified_outlined, size: 58, color: Color(0xFF18784E)),
          SizedBox(height: 14),
          Text(
            'لا توجد أخطاء مسجلة',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.bold,
              color: Color(0xFF174D3C),
            ),
          ),
          SizedBox(height: 8),
          Text(
            'ستظهر هنا الأخطاء التي يتم التأكد منها وتسجيلها أثناء التلاوة.',
            textAlign: TextAlign.center,
            style: TextStyle(height: 1.6, color: Color(0xFF64736B)),
          ),
        ],
      ),
    );
  }

  Widget _errorCard(RecitationError error) {
    return Container(
      margin: const EdgeInsets.only(bottom: 13),
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: const Color(0xFFE5E9E4)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'سورة ${error.surahName}  •  الآية ${error.ayahNumber}',
                  style: const TextStyle(
                    color: Color(0xFF64736B),
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (error.reviewed)
                const Chip(
                  avatar: Icon(Icons.check_circle, size: 16),
                  label: Text('تمت المراجعة'),
                  visualDensity: VisualDensity.compact,
                )
              else
                const Chip(
                  label: Text('بحاجة للمراجعة'),
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          const SizedBox(height: 12),
          const Text(
            'الكلمة التي نُطقت',
            textAlign: TextAlign.center,
            style: TextStyle(color: Color(0xFF7B7770), fontSize: 12),
          ),
          const SizedBox(height: 4),
          Text(
            error.wrongText,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 29,
              fontWeight: FontWeight.bold,
              color: Color(0xFFC43F38),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'الكلمة الصحيحة',
            textAlign: TextAlign.center,
            style: TextStyle(color: Color(0xFF7B7770), fontSize: 12),
          ),
          const SizedBox(height: 4),
          Text(
            error.correctText,
            textAlign: TextAlign.center,
            style: const TextStyle(
              fontSize: 29,
              fontWeight: FontWeight.bold,
              color: Color(0xFF18784E),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            'رقم الكلمة ${error.wordNumber}  •  الصفحة ${error.pageNumber}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Color(0xFF64736B), fontSize: 12),
          ),
          const Divider(height: 24),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: error.userAudioPath == null
                      ? null
                      : () => _audioUnavailable(
                          'مشغل تسجيلات المستخدم لم يُربط بعد',
                        ),
                  icon: const Icon(Icons.headphones),
                  label: const Text('استمع لتلاوتي'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFFB83E38),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: error.husaryAudioPath == null
                      ? null
                      : () => _audioUnavailable('مشغل صوت الحصري لم يُربط بعد'),
                  icon: const Icon(Icons.volume_up),
                  label: const Text('استمع للحصري'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF18784E),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          FilledButton.icon(
            onPressed: null,
            icon: const Icon(Icons.mic),
            label: const Text('أعد تسميع هذه الكلمة'),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFF17634B),
            ),
          ),
          Row(
            children: [
              TextButton.icon(
                onPressed: () => _markReviewed(error),
                icon: Icon(
                  error.reviewed ? Icons.undo : Icons.check_circle_outline,
                ),
                label: Text(error.reviewed ? 'إلغاء المراجعة' : 'تمت المراجعة'),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'حذف الخطأ',
                onPressed: () => _deleteError(error),
                icon: const Icon(Icons.delete_outline, color: Colors.red),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
