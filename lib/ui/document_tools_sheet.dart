// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart' as fs;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../data/library_repository.dart';
import '../domain/library.dart';
import '../domain/page_edit.dart';
import '../domain/page_list.dart';
import '../domain/page_marks.dart';
import '../services/document_share.dart';
import '../services/document_tools.dart';
import 'strings.dart';

/// What a tool did: a new library document, or only a message to show.
typedef ToolResult = ({PaperDocument? document, String message});

enum _Tool { numbers, watermark, password, compress, pictures, searchable }

/// Lets the person pick a tool, asks for its options, runs it and returns
/// what happened. Null when nothing was done.
Future<ToolResult?> showDocumentTools(
  BuildContext context, {
  required LibraryRepository repository,
  required PaperDocument document,
  required PaperStrings strings,
  DocumentTools? tools,
}) async {
  final tool = await showDialog<_Tool>(
    context: context,
    builder: (_) => _ToolList(strings),
  );
  if (tool == null || !context.mounted) return null;
  return _ToolRun(
    repository,
    document,
    strings,
    tools ?? DocumentTools(repository),
  ).run(context, tool);
}

class _ToolList extends StatelessWidget {
  const _ToolList(this.s);
  final PaperStrings s;

  static const _icons = {
    _Tool.numbers: Icons.format_list_numbered,
    _Tool.watermark: Icons.branding_watermark_outlined,
    _Tool.password: Icons.lock_outline,
    _Tool.compress: Icons.compress,
    _Tool.pictures: Icons.image_outlined,
    _Tool.searchable: Icons.document_scanner_outlined,
  };

  @override
  Widget build(BuildContext context) => SimpleDialog(
    title: Text(s['pdfToolsTitle']),
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
        child: Text(
          s['pdfToolsDetail'],
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ),
      for (final tool in _Tool.values)
        ListTile(
          key: ValueKey('tool-${tool.name}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 24),
          leading: Icon(_icons[tool]),
          title: Text(s[_name(tool)]),
          subtitle: Text(s['${_name(tool)}Detail']),
          onTap: () => Navigator.pop(context, tool),
        ),
    ],
  );

  static String _name(_Tool tool) =>
      'tool${tool.name[0].toUpperCase()}${tool.name.substring(1)}';
}

class _ToolRun {
  _ToolRun(this.repository, this.document, this.s, this.tools);
  final LibraryRepository repository;
  final PaperDocument document;
  final PaperStrings s;
  final DocumentTools tools;

  Future<ToolResult?> run(BuildContext context, _Tool tool) async {
    final Uint8List bytes;
    final int pages;
    try {
      bytes = await tools.read(document);
      pages = await DocumentTools.pageCount(bytes);
    } catch (_) {
      return (document: null, message: s['toolError']);
    }
    if (!context.mounted) return null;
    switch (tool) {
      case _Tool.numbers:
        final options = await showDialog<PageNumberOptions>(
          context: context,
          builder: (_) => PageNumbersDialog(strings: s, pageCount: pages),
        );
        if (options == null || !context.mounted) return null;
        return _make(
          context,
          'numbersSuffix',
          pages,
          (_) => tools.addPageNumbers(bytes, options),
        );
      case _Tool.watermark:
        final options = await showDialog<WatermarkOptions>(
          context: context,
          builder: (_) => WatermarkDialog(strings: s),
        );
        if (options == null || !context.mounted) return null;
        return _make(
          context,
          'watermarkSuffix',
          pages,
          (_) => tools.addWatermark(bytes, options),
          error: 'toolLetters',
        );
      case _Tool.password:
        final password = await showDialog<String>(
          context: context,
          builder: (_) => PasswordDialog(strings: s),
        );
        if (password == null || !context.mounted) return null;
        return _make(
          context,
          'passwordSuffix',
          pages,
          (_) => tools.addPassword(bytes, password),
          password: password,
        );
      case _Tool.compress:
        return _compress(context, bytes, pages);
      case _Tool.pictures:
        return _pictures(context, bytes, pages);
      case _Tool.searchable:
        return _searchable(context, bytes, pages);
    }
  }

  String _title(String suffix) => editedTitle(document.title, s[suffix]);

  Future<ToolResult?> _make(
    BuildContext context,
    String suffix,
    int pages,
    Future<Uint8List> Function(ToolProgress) work, {
    String? password,
    String? error,
  }) async {
    try {
      final saved = await showProgress(
        context,
        strings: s,
        work: (progress) async => tools.saveToLibrary(
          await work(progress),
          title: _title(suffix),
          pageCount: pages,
          password: password,
        ),
      );
      return (document: saved, message: s['editSaved']);
    } on LibraryFormatException catch (e) {
      final letters = e.message.startsWith('Only Latin');
      return (
        document: null,
        message: s[letters && error != null ? error : 'toolError'],
      );
    } catch (_) {
      return (document: null, message: s['toolError']);
    }
  }

  static String _size(int bytes) => bytes < 1048576
      ? '${(bytes / 1024).ceil()} KiB'
      : '${(bytes / 1048576).toStringAsFixed(1)} MiB';

  Future<ToolResult?> _compress(
    BuildContext context,
    Uint8List bytes,
    int pages,
  ) async {
    final level = await showDialog<CompressionLevel>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(s['toolCompress']),
        children: [
          for (final level in CompressionLevel.values)
            ListTile(
              key: ValueKey('compress-${level.name}'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(s['compress${_cap(level.name)}']),
              subtitle: Text(s['compress${_cap(level.name)}Detail']),
              onTap: () => Navigator.pop(context, level),
            ),
        ],
      ),
    );
    if (level == null || !context.mounted) return null;
    try {
      final saved = await showProgress<(PaperDocument, int)?>(
        context,
        strings: s,
        work: (_) async {
          final smaller = await tools.compress(bytes, level);
          // Not worth a second document for a few bytes.
          if (smaller.length > bytes.length * 0.98) return null;
          final saved = await tools.saveToLibrary(
            smaller,
            title: _title('compressSuffix'),
            pageCount: pages,
          );
          return (saved, smaller.length);
        },
      );
      if (saved == null) return (document: null, message: s['compressNone']);
      return (
        document: saved.$1,
        message: s['compressDone']
            .replaceAll('{before}', _size(bytes.length))
            .replaceAll('{after}', _size(saved.$2)),
      );
    } catch (_) {
      return (document: null, message: s['toolError']);
    }
  }

  static String _cap(String name) =>
      '${name[0].toUpperCase()}${name.substring(1)}';

  Future<ToolResult?> _pictures(
    BuildContext context,
    Uint8List bytes,
    int pages,
  ) async {
    final options = await showDialog<PictureOptions>(
      context: context,
      builder: (_) => PicturesDialog(strings: s, pageCount: pages),
    );
    if (options == null || !context.mounted) return null;
    final jpeg = options.format == PictureFormat.jpeg;
    final base = DocumentShare.safeName(document.title);
    String name(int index) {
      final page = '${options.pages[index]}'.padLeft('$pages'.length, '0');
      return '$base-$page.${jpeg ? 'jpg' : 'png'}';
    }

    final toFolder = Platform.isMacOS || Platform.isWindows || Platform.isLinux;
    String? folder;
    if (toFolder) {
      folder = await fs.getDirectoryPath(confirmButtonText: s['picturesMake']);
      if (folder == null || !context.mounted) return null;
    }
    final box = context.findRenderObject();
    final origin = box is RenderBox && box.hasSize
        ? box.localToGlobal(Offset.zero) & box.size
        : const Rect.fromLTWH(0, 0, 1, 1);
    try {
      final count = await showProgress<int>(
        context,
        strings: s,
        canStop: true,
        work: (progress) async {
          var done = 0;
          final pictures = tools
              .toPictures(
                bytes,
                options.pages,
                dpi: options.sharp ? 300 : 150,
                format: options.format,
              )
              .map((picture) {
                if (progress.isStopped) throw const CancelledException();
                progress.value = ++done / options.pages.length;
                return picture;
              });
          if (folder == null) {
            await DocumentShare().sharePictures(
              pictures: pictures,
              name: name,
              mimeType: jpeg ? 'image/jpeg' : 'image/png',
              origin: origin,
            );
          } else {
            var index = 0;
            await for (final picture in pictures) {
              await _writeNew(folder, name(index++), picture);
            }
          }
          return done;
        },
      );
      // The share sheet says for itself what happened to shared pictures.
      return folder == null
          ? null
          : (
              document: null,
              message: s['picturesDone'].replaceAll('{count}', '$count'),
            );
    } on CancelledException {
      return null;
    } catch (_) {
      return (document: null, message: s['picturesError']);
    }
  }

  /// Creates a file without ever replacing one with the same name.
  static Future<void> _writeNew(
    String folder,
    String name,
    Uint8List bytes,
  ) async {
    final base = p.basenameWithoutExtension(name), ending = p.extension(name);
    for (var i = 1; i < 1000; i++) {
      final path = p.join(folder, i == 1 ? name : '$base ($i)$ending');
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        continue;
      }
      final file = await File(path).create(exclusive: true);
      await file.writeAsBytes(bytes, flush: true);
      return;
    }
    throw const FileSystemException('No free file name.');
  }

  Future<ToolResult?> _searchable(
    BuildContext context,
    Uint8List bytes,
    int pages,
  ) async {
    final start = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s['toolSearchable']),
        content: SizedBox(
          width: 420,
          child: SingleChildScrollView(child: Text(s['searchableDetail'])),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s['cancel']),
          ),
          FilledButton(
            key: const ValueKey('searchable-start'),
            onPressed: () => Navigator.pop(context, true),
            child: Text(s['searchableStart']),
          ),
        ],
      ),
    );
    if (start != true || !context.mounted) return null;
    try {
      final done = await showProgress<(PaperDocument, int)?>(
        context,
        strings: s,
        canStop: true,
        work: (progress) async {
          final read = await tools.makeSearchable(
            bytes,
            onProgress: (v) => progress.value = v,
            isCancelled: () => progress.isStopped,
          );
          if (read == null) return null;
          final saved = await tools.saveToLibrary(
            read.bytes,
            title: _title('searchableSuffix'),
            pageCount: pages,
          );
          return (saved, read.pages);
        },
      );
      if (done == null) return (document: null, message: s['searchableNone']);
      return (
        document: done.$1,
        message: s['searchableDone'].replaceAll('{count}', '${done.$2}'),
      );
    } on CancelledException {
      return null;
    } catch (_) {
      return (document: null, message: s['toolError']);
    }
  }
}

/// How far a running task is, and whether the person asked it to stop.
class ToolProgress extends ValueNotifier<double?> {
  ToolProgress() : super(null);
  bool isStopped = false;
}

/// Runs [work] behind a dialog that cannot be closed by accident.
Future<T> showProgress<T>(
  BuildContext context, {
  required PaperStrings strings,
  required Future<T> Function(ToolProgress progress) work,
  bool canStop = false,
}) async {
  final progress = ToolProgress();
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: SizedBox(
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(strings['toolWorking']),
              const SizedBox(height: 16),
              ValueListenableBuilder(
                valueListenable: progress,
                builder: (_, value, _) => LinearProgressIndicator(value: value),
              ),
            ],
          ),
        ),
        actions: [
          if (canStop)
            StatefulBuilder(
              builder: (context, setState) => TextButton(
                onPressed: progress.isStopped
                    ? null
                    : () => setState(() => progress.isStopped = true),
                child: Text(strings['toolStop']),
              ),
            ),
        ],
      ),
    ),
  );
  unawaited(navigator.push(route));
  try {
    return await work(progress);
  } finally {
    if (route.isActive) navigator.removeRoute(route);
  }
}

class PageNumbersDialog extends StatefulWidget {
  const PageNumbersDialog({
    required this.strings,
    required this.pageCount,
    super.key,
  });
  final PaperStrings strings;
  final int pageCount;
  @override
  State<PageNumbersDialog> createState() => _PageNumbersDialogState();
}

class _PageNumbersDialogState extends State<PageNumbersDialog> {
  final _first = TextEditingController(text: '1');
  final _start = TextEditingController(text: '1');
  PageNumberPlace _place = PageNumberPlace.bottomCenter;
  bool _total = false;
  late bool _arabic = widget.strings.isArabic;
  String? _firstError, _startError;

  @override
  void dispose() {
    _first.dispose();
    _start.dispose();
    super.dispose();
  }

  void _done() {
    final s = widget.strings;
    int? number(String text, int min, int max) {
      final value = parsePageList(text, 100000)?.singleOrNull;
      return value != null && value >= min && value <= max ? value : null;
    }

    String error(int min, int max) => s['numbersInvalid']
        .replaceAll('{min}', '$min')
        .replaceAll('{max}', '$max');
    final first = number(_first.text, 1, widget.pageCount);
    final start = number(_start.text, 1, 99999);
    if (first == null || start == null) {
      setState(() {
        _firstError = first == null ? error(1, widget.pageCount) : null;
        _startError = start == null ? error(1, 99999) : null;
      });
      return;
    }
    Navigator.pop(
      context,
      PageNumberOptions(
        place: _place,
        firstPage: first,
        startAt: start,
        showTotal: _total,
        arabicDigits: _arabic,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    return AlertDialog(
      title: Text(s['toolNumbers']),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 6),
              DropdownButtonFormField<PageNumberPlace>(
                initialValue: _place,
                isExpanded: true,
                decoration: InputDecoration(labelText: s['numbersPlace']),
                items: [
                  for (final place in PageNumberPlace.values)
                    DropdownMenuItem(
                      value: place,
                      child: Text(s['numbers${_ToolRun._cap(place.name)}']),
                    ),
                ],
                onChanged: (v) => setState(() => _place = v ?? _place),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _first,
                onChanged: (_) => setState(() => _firstError = null),
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: s['numbersFirst'],
                  errorText: _firstError,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _start,
                onChanged: (_) => setState(() => _startError = null),
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: s['numbersStart'],
                  errorText: _startError,
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s['numbersTotal']),
                value: _total,
                onChanged: (v) => setState(() => _total = v),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s['numbersArabic']),
                value: _arabic,
                onChanged: (v) => setState(() => _arabic = v),
              ),
            ],
          ),
        ),
      ),
      actions: _actions(context, s, _done),
    );
  }
}

List<Widget> _actions(
  BuildContext context,
  PaperStrings s,
  VoidCallback onDone, [
  String label = 'toolMake',
]) => [
  TextButton(onPressed: () => Navigator.pop(context), child: Text(s['cancel'])),
  FilledButton(
    key: const ValueKey('tool-make'),
    onPressed: onDone,
    child: Text(s[label]),
  ),
];

class WatermarkDialog extends StatefulWidget {
  const WatermarkDialog({required this.strings, super.key});
  final PaperStrings strings;
  @override
  State<WatermarkDialog> createState() => _WatermarkDialogState();
}

class _WatermarkDialogState extends State<WatermarkDialog> {
  late final _text = TextEditingController(
    text: widget.strings['watermarkSample'],
  );
  double _opacity = 0.2;
  bool _slanted = true;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _done() {
    final text = _text.text.trim();
    if (text.isEmpty) {
      setState(() => _error = widget.strings['watermarkRequired']);
      return;
    }
    Navigator.pop(
      context,
      WatermarkOptions(text: text, opacity: _opacity, diagonal: _slanted),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    return AlertDialog(
      title: Text(s['toolWatermark']),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 6),
              TextField(
                key: const ValueKey('watermark-text'),
                controller: _text,
                autofocus: true,
                maxLength: WatermarkOptions.maxLength,
                onChanged: (_) => setState(() => _error = null),
                decoration: InputDecoration(
                  labelText: s['watermarkText'],
                  errorText: _error,
                ),
              ),
              Row(
                children: [
                  Text(s['watermarkStrength']),
                  Expanded(
                    child: Slider(
                      value: _opacity,
                      min: 0.05,
                      max: 0.6,
                      divisions: 11,
                      label: '${(_opacity * 100).round()}%',
                      onChanged: (v) => setState(() => _opacity = v),
                    ),
                  ),
                ],
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s['watermarkDiagonal']),
                value: _slanted,
                onChanged: (v) => setState(() => _slanted = v),
              ),
            ],
          ),
        ),
      ),
      actions: _actions(context, s, _done),
    );
  }
}

class PasswordDialog extends StatefulWidget {
  const PasswordDialog({required this.strings, super.key});
  final PaperStrings strings;
  @override
  State<PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<PasswordDialog> {
  final _first = TextEditingController(), _again = TextEditingController();
  bool _show = false;
  String? _firstError, _againError;

  @override
  void dispose() {
    _first.dispose();
    _again.dispose();
    super.dispose();
  }

  void _done() {
    final s = widget.strings;
    final password = _first.text;
    final firstError = password.runes.length < 6
        ? s['passwordShort']
        : utf8.encode(password).length > 127
        ? s['passwordLong']
        : null;
    final againError = _again.text == password ? null : s['passwordDifferent'];
    if (firstError != null || againError != null) {
      setState(() {
        _firstError = firstError;
        _againError = againError;
      });
      return;
    }
    Navigator.pop(context, password);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    Widget field(
      String key,
      TextEditingController controller,
      String label,
      String? error,
    ) => TextField(
      key: ValueKey(key),
      controller: controller,
      obscureText: !_show,
      enableSuggestions: false,
      autocorrect: false,
      autofocus: key == 'password-new',
      onChanged: (_) {
        if (_firstError != null || _againError != null) {
          setState(() => _firstError = _againError = null);
        }
      },
      decoration: InputDecoration(labelText: s[label], errorText: error),
    );
    return AlertDialog(
      title: Text(s['toolPassword']),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(s['passwordMakeDetail']),
              const SizedBox(height: 16),
              field('password-new', _first, 'passwordNew', _firstError),
              const SizedBox(height: 16),
              field('password-again', _again, 'passwordAgain', _againError),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s['passwordShow']),
                value: _show,
                onChanged: (v) => setState(() => _show = v),
              ),
            ],
          ),
        ),
      ),
      actions: _actions(context, s, _done),
    );
  }
}

typedef PictureOptions = ({List<int> pages, PictureFormat format, bool sharp});

class PicturesDialog extends StatefulWidget {
  const PicturesDialog({
    required this.strings,
    required this.pageCount,
    super.key,
  });
  final PaperStrings strings;
  final int pageCount;
  @override
  State<PicturesDialog> createState() => _PicturesDialogState();
}

class _PicturesDialogState extends State<PicturesDialog> {
  late final _pages = TextEditingController(
    text: widget.pageCount == 1 ? '1' : '1-${widget.pageCount}',
  );
  PictureFormat _format = PictureFormat.jpeg;
  bool _sharp = false;
  String? _error;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  void _done() {
    final pages = parsePageList(_pages.text, widget.pageCount);
    if (pages == null) {
      setState(
        () => _error = widget.strings['picturesPagesInvalid'].replaceAll(
          '{count}',
          '${widget.pageCount}',
        ),
      );
      return;
    }
    Navigator.pop<PictureOptions>(context, (
      pages: pages,
      format: _format,
      sharp: _sharp,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.strings;
    return AlertDialog(
      title: Text(s['toolPictures']),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(height: 6),
              TextField(
                key: const ValueKey('pictures-pages'),
                controller: _pages,
                onChanged: (_) => setState(() => _error = null),
                decoration: InputDecoration(
                  labelText: s['picturesPages'],
                  errorText: _error,
                ),
              ),
              const SizedBox(height: 16),
              Text(s['picturesFormat']),
              const SizedBox(height: 8),
              SegmentedButton<PictureFormat>(
                segments: const [
                  ButtonSegment(value: PictureFormat.jpeg, label: Text('JPEG')),
                  ButtonSegment(value: PictureFormat.png, label: Text('PNG')),
                ],
                selected: {_format},
                onSelectionChanged: (v) => setState(() => _format = v.first),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s['picturesSharp']),
                value: _sharp,
                onChanged: (v) => setState(() => _sharp = v),
              ),
            ],
          ),
        ),
      ),
      actions: _actions(context, s, _done, 'picturesMake'),
    );
  }
}
