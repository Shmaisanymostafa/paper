// Copyright (c) 2026 Cave. See AUTHORS.md.
// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../data/library_repository.dart';
import '../domain/library.dart';
import '../domain/line_focus.dart';
import '../domain/note_changes.dart';
import '../domain/page_display.dart';
import '../services/exclusive_pdf_save.dart';
import '../services/document_share.dart';
import '../services/pdf_annotation_reader.dart';
import '../services/pdf_annotation_writer.dart';
import '../services/document_print.dart';
import '../services/exclusive_file_save.dart';
import '../services/page_copy.dart';
import 'strings.dart';
import 'page_navigation.dart';
import 'page_copy_dialog.dart';
import 'document_tools_sheet.dart';
import 'mark_editor_screen.dart';
import 'page_editor_screen.dart';
import '../domain/page_edit.dart';
import 'page_display_dialog.dart';
import 'reader_focus_frame.dart';
import 'line_focus_layer.dart';
import 'note_editor_dialog.dart';
import 'reader_panel_sheet.dart';
import 'reader_scroll_handle.dart';
import 'reader_scroll_physics.dart';
import 'selection_actions.dart';
import 'page_thumbnails.dart';
import 'ink_drawing.dart';

class ReaderScreen extends StatefulWidget {
  const ReaderScreen({
    required this.repository,
    required this.document,
    required this.strings,
    this.readerClosed,
    super.key,
  });
  final LibraryRepository repository;
  final PaperDocument document;
  final PaperStrings strings;

  /// Fires when another reader closes; it may have changed this document.
  final Listenable? readerClosed;
  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen>
    with WidgetsBindingObserver {
  final _controller = PdfViewerController();
  final _documentShare = DocumentShare();
  bool _sharing = false, _printing = false, _copyingPages = false;
  bool _savingHighlights = false;
  int _pinnedTools = 0;
  PageDisplay _display = (
    spread: PageSpread.single,
    darkPages: false,
    highlightLinks: false,
  );
  bool _pinsReady = false, _customizing = false, _focusMode = false;
  bool _encrypted = true, _allowsPrinting = false, _uniformPages = false;
  double _printWidth = 0, _printHeight = 0;
  final _documentPrint = DocumentPrint();
  final _searchField = TextEditingController();
  final _searchFocus = FocusNode();
  final _mobilePanel = ReaderPanelSession();
  final _panelChanges = ValueNotifier<int>(0);
  late PaperDocument _document;
  PaperNote? _removedNote;
  int _removedNoteIndex = 0;
  bool _undoingNote = false;
  PdfTextSearchSession? _searcher;
  List<PdfOutlineNode> _outline = [];
  List<PdfPageTextRange> _selection = [];
  Timer? _pageTimer;
  int _page = 1, _pageCount = 0, _reload = 0, _tab = 0, _selectionVersion = 0;
  bool _panelVisible = true, _saving = false, _closing = false;
  bool _panelChangedLocally = false;
  bool _drawing = false;
  int _penColor = defaultPenColor, _highlightColor = defaultHighlightColor;
  // Page -> the drawing note strokes on that page are added to while drawing.
  final _drawSession = <int, String>{};
  // Note ids, one entry per stroke, newest last: what Undo takes back.
  final _strokeHistory = <String>[];
  List<EmbeddedAnnotation>? _embedded;
  bool _loadingEmbedded = false;
  int _embeddedFor = -1;
  // On phones and tablets the bars float over the page, so hiding them never
  // moves the text.
  bool _floatingBars = false, _barsHidden = false;
  final _bottomBarKey = GlobalKey();
  double _bottomBarHeight = 0;
  // Screen pixels per document unit when the document fills the width.
  double _fitZoom = 0;
  double _dragStartY = 0, _movedY = 0, _movedZoom = 0;
  DateTime? _scrolledAt;
  bool _touchStoppedScroll = false;
  final _lineLayer = GlobalKey<LineFocusLayerState>();
  bool _lineFocus = false;
  double _lineDimness = defaultLineDimness;
  double _darkLineDimness = defaultDarkLineDimness;
  int _focusLineCount = 1;
  PaperStrings get s => widget.strings;

  @override
  void initState() {
    super.initState();
    _document = widget.document;
    _page = _document.lastPage;
    WidgetsBinding.instance.addObserver(this);
    _controller.addListener(_viewMoved);
    widget.readerClosed?.addListener(_reloadDocument);
    unawaited(_loadPins());
  }

  Future<void> _loadPins() => _safely(() async {
    final state = await widget.repository.load();
    if (mounted) {
      setState(() {
        _pinnedTools = state.settings.pinnedTools;
        _penColor = state.settings.penColor;
        _highlightColor = state.settings.highlightColor;
        _display = (
          spread: state.settings.pageSpread,
          darkPages: state.settings.darkPages,
          highlightLinks: state.settings.highlightLinks,
        );
        _lineDimness = state.settings.lineDimness;
        _darkLineDimness = state.settings.darkLineDimness;
        _focusLineCount = state.settings.focusLineCount;
        if (!_panelChangedLocally) {
          _panelVisible = state.settings.readerPanelVisible;
        }
        _pinsReady = true;
      });
      if (_pageCount > 0 && _display.spread != PageSpread.single) {
        _fitAfterLayout(_page);
      }
    }
  });

  void _setPanelVisible(bool visible) {
    _panelChangedLocally = true;
    setState(() => _panelVisible = visible);
    unawaited(
      _safely(() async {
        await widget.repository.setReaderPanelVisible(visible);
      }),
    );
  }

  List<_ReaderTool> get _tools => [
    const _ReaderTool('note', 'newNote', Icons.sticky_note_2_outlined, 1),
    const _ReaderTool('highlight', 'highlight', Icons.highlight, 2),
    const _ReaderTool('contents', 'outline', Icons.format_list_bulleted, 4),
    const _ReaderTool('notes', 'notes', Icons.notes, 8),
    if (DocumentPrint.supported)
      const _ReaderTool('print', 'printDocument', Icons.print_outlined, 16),
    if (DocumentShare.supported)
      const _ReaderTool('share', 'shareDocument', Icons.share_outlined, 32),
    const _ReaderTool('export', 'export', Icons.file_upload_outlined, 64),
    const _ReaderTool(
      'import',
      'importNotes',
      Icons.file_download_outlined,
      128,
    ),
    const _ReaderTool(_lineFocusTool, 'lineFocus', Icons.line_weight, 256),
  ];

  bool _toolEnabled(_ReaderTool tool) =>
      _pageCount > 0 &&
      !(tool.id == 'print' && _printing) &&
      !(tool.id == 'share' && _sharing);

  Future<void> _customizeToolbar() async {
    if (_customizing || !_pinsReady) return;
    setState(() => _customizing = true);
    var selected = _pinnedTools;
    try {
      final result = await showDialog<int>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, refresh) => AlertDialog(
            title: Text(s['toolbarCustomize']),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(s['toolbarDetail']),
                    for (final tool in _tools)
                      CheckboxListTile(
                        title: Text(s[tool.label]),
                        secondary: Icon(tool.icon),
                        value: (selected & tool.bit) != 0,
                        onChanged: (checked) => refresh(() {
                          selected = checked == true
                              ? selected | tool.bit
                              : selected & ~tool.bit;
                        }),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(s['cancel']),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, selected),
                child: Text(s['save']),
              ),
            ],
          ),
        ),
      );
      if (result == null || !mounted) return;
      final state = await widget.repository.setPinnedTools(result);
      if (mounted) setState(() => _pinnedTools = state.settings.pinnedTools);
    } catch (_) {
      _message('storageError');
    } finally {
      if (mounted) setState(() => _customizing = false);
    }
  }

  void _selectTool(String value) {
    switch (value) {
      case _lineFocusTool:
        _setLineFocus(!_lineFocus);
      case 'focus':
        setState(() {
          if (_floatingBars) {
            _barsHidden = true;
          } else {
            _focusMode = true;
          }
        });
      case 'mark':
        unawaited(_markPages());
      case 'pdfTools':
        unawaited(_openTools());
      case 'editPages':
        unawaited(_editPages());
      case 'copyPages':
        unawaited(_copyPages());
      case 'saveHighlights':
        unawaited(_saveWithHighlights());
      case 'draw':
        _setDrawing(true);
      case 'highlightColor':
        unawaited(_chooseHighlightColor());
      case 'display':
        unawaited(_changeDisplay());
      case 'customize':
        unawaited(_customizeToolbar());
      case 'note':
        unawaited(_addNote());
      case 'highlight':
        unawaited(_highlight());
      case 'contents':
        _openPanel(1);
      case 'notes':
        _openPanel(3);
      case 'print':
        unawaited(_printDocument());
      case 'share':
        unawaited(_shareDocument());
      case 'export':
        unawaited(_export());
      case 'import':
        unawaited(_importNotes());
      case 'info':
        unawaited(
          showDialog<void>(
            context: context,
            builder: (_) => AlertDialog(
              title: Text(s['limitations']),
              content: Text(s['readOnlyForms']),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(s['close']),
                ),
              ],
            ),
          ),
        );
    }
  }

  Widget _toolLabel(IconData icon, String label) => Row(
    children: [
      Icon(icon, size: 20),
      const SizedBox(width: 12),
      Flexible(child: Text(s[label])),
    ],
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A screen reader cannot see that a tap brings the bars back, so they stay.
    _floatingBars =
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS) &&
        !MediaQuery.accessibleNavigationOf(context);
  }

  @override
  void dispose() {
    _controller.removeListener(_viewMoved);
    WidgetsBinding.instance.removeObserver(this);
    widget.readerClosed?.removeListener(_reloadDocument);
    _pageTimer?.cancel();
    _searcher?.removeListener(_refreshSearch);
    _searcher?.dispose();
    _searchField.dispose();
    _searchFocus.dispose();
    _panelChanges.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      _pageTimer?.cancel();
      unawaited(_savePage());
    }
  }

  void _reloadDocument() => unawaited(
    _safely(() async {
      final state = await widget.repository.load();
      final document = state.find(_document.id);
      if (document == null || !mounted) return;
      setState(() => _document = document);
      _panelChanges.value++;
      if (_controller.isReady) _controller.invalidate();
    }),
  );

  void _refreshSearch() {
    if (mounted) {
      setState(() {});
      _panelChanges.value++;
    }
  }

  void _message(String key) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(s[key])));
    }
  }

  Future<void> _update(PaperDocument Function(PaperDocument) change) async {
    if (mounted) setState(() => _saving = true);
    try {
      final library = await widget.repository.updateDocument(
        _document.id,
        change,
      );
      if (mounted) {
        setState(() => _document = library.find(_document.id)!);
        _panelChanges.value++;
        if (_controller.isReady) _controller.invalidate();
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _safely(
    Future<void> Function() action, {
    String error = 'storageError',
  }) async {
    try {
      await action();
    } catch (_) {
      _message(error);
    }
  }

  Future<void> _savePosition({int? page, DateTime? openedAt}) async {
    final library = await widget.repository.savePosition(
      _document.id,
      page: page,
      openedAt: openedAt,
    );
    if (mounted) setState(() => _document = library.find(_document.id)!);
  }

  Future<void> _savePage() async {
    if (_pageCount == 0) return;
    final page = _page.clamp(1, _pageCount).toInt();
    await _safely(() => _savePosition(page: page));
  }

  Future<void> _ready(
    PdfDocument document,
    PdfViewerController controller,
  ) async {
    if (!mounted) return;
    final version = _reload;
    _searcher?.removeListener(_refreshSearch);
    _searcher?.dispose();
    _searcher = PdfTextSearchSession(controller, onNavigateToMatch: _showMatch)
      ..addListener(_refreshSearch);
    setState(() {
      _printWidth = document.pages.isEmpty ? 0 : document.pages.first.width;
      _printHeight = document.pages.isEmpty ? 0 : document.pages.first.height;
      _uniformPages =
          document.pages.isNotEmpty &&
          document.pages.every(
            (page) =>
                (page.width - _printWidth).abs() < 0.1 &&
                (page.height - _printHeight).abs() < 0.1,
          );
      _encrypted = document.isEncrypted;
      _allowsPrinting = document.permissions?.allowsPrinting ?? true;
      _pageCount = document.pages.length;
      _page = _document.lastPage.clamp(1, max(1, _pageCount)).toInt();
    });
    if (_floatingBars || _display.spread != PageSpread.single) {
      _fitAfterLayout(_page, duration: Duration.zero);
    }
    await _safely(() => _savePosition(openedAt: DateTime.now().toUtc()));
    final pages = document.pages.length;
    // The count never changes for a fingerprint, so one snapshot stores it.
    if (_document.pageCount != pages && pages >= 1 && pages <= 100000) {
      await _safely(() => _update((doc) => doc.copyWith(pageCount: pages)));
    }
    try {
      final outline = await document.loadOutline();
      if (mounted && version == _reload) setState(() => _outline = outline);
    } catch (_) {
      if (mounted && version == _reload) setState(() => _outline = []);
    }
  }

  void _pageChanged(int? page) {
    if (page == null || !mounted) return;
    // Viewer callbacks can occur during its own build.
    scheduleMicrotask(() {
      if (!mounted) return;
      setState(() => _page = page);
      _panelChanges.value++;
      _pageTimer?.cancel();
      _pageTimer = Timer(
        const Duration(milliseconds: 500),
        () => unawaited(_savePage()),
      );
    });
  }

  Future<void> _bookmark() {
    final page = _page;
    return _safely(
      () => _update(
        (doc) => doc.copyWith(
          bookmarks: doc.bookmarks.contains(page)
              ? doc.bookmarks.where((p) => p != page).toList()
              : [...doc.bookmarks, page],
        ),
      ),
    );
  }

  Future<void> _closeReader() async {
    if (_closing) return;
    _closing = true;
    _pageTimer?.cancel();
    final route = ModalRoute.of(context);
    try {
      await _savePage();
      // Another route may have opened while persistence was pending.
      if (mounted && route?.isCurrent == true) Navigator.of(context).pop();
    } finally {
      _closing = false;
    }
  }

  Future<void> _addNote({int? selectedPage, String initialText = ''}) async {
    final page = selectedPage ?? _page;
    final text = await showDialog<String>(
      context: context,
      builder: (_) => NoteEditorDialog(
        title: '${s['newNote']} · ${s['page']} $page',
        strings: s,
        initialText: initialText,
      ),
    );
    if (text == null || !mounted) return;
    await _safely(
      () => _update(
        (doc) => doc.copyWith(
          notes: [
            ...doc.notes,
            PaperNote(
              id: _noteId(),
              page: page,
              text: text,
              createdAt: DateTime.now().toUtc(),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _editNote(PaperNote note) async {
    final text = await showDialog<String>(
      context: context,
      builder: (_) => NoteEditorDialog(
        title: '${s['readerEditNote']} · ${s['page']} ${note.page}',
        strings: s,
        initialText: note.text,
        allowEmpty: note.boxes.isNotEmpty || note.isDrawing,
      ),
    );
    if (text == null || !mounted || text == note.text) return;
    await _safely(
      () => _update((doc) => NoteChanges.edit(doc, note, text)),
      error: 'readerNoteConflict',
    );
  }

  Future<void> _removeNote(PaperNote note) async {
    final index = _document.notes.indexWhere((n) => n.id == note.id);
    try {
      await _update((doc) => NoteChanges.remove(doc, note));
      if (!mounted) return;
      setState(() {
        _removedNote = note;
        _removedNoteIndex = index;
      });
      _panelChanges.value++;
    } catch (_) {
      _message('readerNoteConflict');
    }
  }

  Future<void> _undoNoteRemoval() async {
    final note = _removedNote;
    final index = _removedNoteIndex;
    if (note == null || _undoingNote) return;
    setState(() => _undoingNote = true);
    _panelChanges.value++;
    try {
      await _update((doc) => NoteChanges.restore(doc, note, index));
      if (mounted && _removedNote?.id == note.id) {
        setState(() => _removedNote = null);
      }
    } catch (_) {
      _message('readerNoteConflict');
    } finally {
      if (mounted) {
        setState(() => _undoingNote = false);
        _panelChanges.value++;
      }
    }
  }

  Future<void> _highlight({List<PdfPageTextRange>? selectedRanges}) async {
    final source = selectedRanges ?? _selection;
    if (source.isEmpty) {
      _message('selectFirst');
      return;
    }
    final selections = List<PdfPageTextRange>.of(source);
    await _safely(
      () => _update((doc) {
        final notes = <PaperNote>[];
        for (final range in selections) {
          final rects = range.pageText.fragments.isEmpty
              ? [range.bounds]
              : range
                    .enumerateFragmentBoundingRects()
                    .map((fragment) => fragment.bounds)
                    .toList();
          final boxes = rects
              .where((r) => r.isNotEmpty && r.left >= 0 && r.bottom >= 0)
              .map((r) => HighlightBox(r.left, r.top, r.right, r.bottom))
              .toList();
          if (boxes.isEmpty) continue;
          notes.add(
            PaperNote(
              id: _noteId(),
              page: range.pageNumber,
              text: range.text.length > 10000
                  ? range.text.substring(0, 10000)
                  : range.text,
              boxes: boxes,
              color: _highlightColor,
              createdAt: DateTime.now().toUtc(),
            ),
          );
        }
        return doc.copyWith(notes: [...doc.notes, ...notes]);
      }),
    );
    _selection = [];
  }

  final _selectionActions = SelectionActionSession();
  Future<void> _annotateSelection(
    PdfViewerContextMenuBuilderParams params, {
    required bool highlight,
  }) async {
    final selectionVersion = _selectionVersion;
    final reload = _reload;
    try {
      await _selectionActions.run<List<PdfPageTextRange>>(
        isCurrent: () =>
            mounted &&
            selectionVersion == _selectionVersion &&
            reload == _reload &&
            params.textSelectionDelegate.isCopyAllowed &&
            params.textSelectionDelegate.hasSelectedText,
        read: params.textSelectionDelegate.getSelectedTextRanges,
        apply: (ranges) async {
          if (ranges.isEmpty) return;
          params.dismissContextMenu();
          if (highlight) {
            await _highlight(selectedRanges: ranges);
          } else {
            final text = StringBuffer();
            for (final range in ranges) {
              if (text.length >= 10000) break;
              if (text.isNotEmpty) text.write('\n');
              final remaining = 10000 - text.length;
              text.write(
                range.text.length > remaining
                    ? range.text.substring(0, remaining)
                    : range.text,
              );
            }
            await _addNote(
              selectedPage: ranges.first.pageNumber,
              initialText: text.toString(),
            );
          }
        },
      );
    } catch (_) {
      if (mounted) _message('selectionActionError');
    }
  }

  void _paintNotes(Canvas canvas, Rect pageRect, PdfPage page) {
    for (final note in _document.notes.where(
      (n) => n.page == page.pageNumber,
    )) {
      if (note.isDrawing) {
        paintInk(canvas, pageRect, page, note);
        continue;
      }
      final paint = Paint()..color = Color(0x66000000 | note.displayColor);
      for (final b in note.boxes) {
        final rect = PdfRect(
          b.left,
          b.top,
          b.right,
          b.bottom,
        ).toRectInDocument(page: page, pageRect: pageRect).intersect(pageRect);
        if (!rect.isEmpty) canvas.drawRect(rect, paint);
      }
    }
  }

  Future<String?> _password() async {
    if (!mounted) return null;
    final field = TextEditingController();
    final password = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s['password']),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(s['passwordDetail']),
              const SizedBox(height: 20),
              TextField(
                controller: field,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                autofocus: true,
                onSubmitted: (v) => Navigator.pop(context, v),
                decoration: InputDecoration(labelText: s['passwordLabel']),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s['cancel']),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, field.text),
            child: Text(s['unlock']),
          ),
        ],
      ),
    );
    field.clear();
    field.dispose();
    return password;
  }

  Future<void> _link(PdfLink link) async {
    if (link.dest != null) {
      await _showDestination(link.dest);
      return;
    }
    final url = link.url;
    if (url == null || !mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s['blockedLink']),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(s['linkDetail']),
              const SizedBox(height: 16),
              SelectableText(url.toString(), textDirection: TextDirection.ltr),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s['close']),
          ),
          TextButton(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: url.toString()));
              if (context.mounted) Navigator.pop(context);
              _message('copied');
            },
            child: Text(s['copy']),
          ),
        ],
      ),
    );
  }

  Future<void> _goTo() async {
    final field = TextEditingController(text: '$_page');
    String? error;
    final number = await showDialog<int>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(s['goTo']),
          content: TextField(
            controller: field,
            autofocus: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: '${s['page']} (1–$_pageCount)',
              errorText: error,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s['cancel']),
            ),
            FilledButton(
              onPressed: () {
                final n = int.tryParse(field.text);
                if (n == null || n < 1 || n > _pageCount) {
                  update(() => error = s['invalidPage']);
                  return;
                }
                Navigator.pop(context, n);
              },
              child: Text(s['goTo']),
            ),
          ],
        ),
      ),
    );
    field.dispose();
    if (number != null && mounted && _controller.isReady) {
      await _showPage(number);
    }
  }

  Future<void> _printDocument() async {
    if (_printing || !_controller.isReady) return;
    if (_encrypted || !_allowsPrinting) {
      _message('printProtected');
      return;
    }
    setState(() => _printing = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(s['printDocument']),
          content: SingleChildScrollView(child: Text(s['printDetail'])),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(s['cancel']),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(s['openPrintDialog']),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted || _closing) return;
      await _documentPrint.print(
        repository: widget.repository,
        document: _document,
        encrypted: _encrypted,
        pageWidth: _printWidth,
        pageHeight: _printHeight,
        uniformPages: _uniformPages,
        allowsPrinting: _allowsPrinting,
        isActive: () => mounted && !_closing,
      );
    } on DocumentPrintException catch (error) {
      _message(error.messageKey);
    } catch (_) {
      _message('printError');
    } finally {
      if (mounted) setState(() => _printing = false);
    }
  }

  Future<void> _shareDocument() async {
    if (_sharing) return;
    setState(() => _sharing = true);
    try {
      final canEmbed = !_encrypted && _document.notes.isNotEmpty;
      final choice = await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(s['shareDocument']),
          content: SingleChildScrollView(child: Text(s['shareDetail'])),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s['cancel']),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, 'pdf'),
              child: Text(s['pdfOnly']),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, 'notes'),
              child: Text(s['pdfAndNotes']),
            ),
            if (canEmbed)
              FilledButton(
                onPressed: () => Navigator.pop(context, 'embedded'),
                child: Text(s['pdfWithHighlights']),
              ),
          ],
        ),
      );
      if (choice == null || !mounted) return;
      final embedded = choice == 'embedded'
          ? await PdfAnnotationWriter().build(
              repository: widget.repository,
              document: _document,
            )
          : null;
      if (!mounted) return;
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      // A valid anchor is required by the iPad and macOS native popover.
      final origin = box.localToGlobal(Offset.zero) & box.size;
      await _documentShare.share(
        repository: widget.repository,
        document: _document,
        origin: origin,
        includeAnnotations: choice == 'notes',
        pdfBytes: embedded,
        isActive: () => mounted && !_closing,
      );
    } catch (_) {
      _message('shareError');
    } finally {
      if (mounted) setState(() => _sharing = false);
    }
  }

  Future<void> _editPages() async {
    if (_pageCount == 0 || _encrypted) return;
    await _savePage();
    if (!mounted) return;
    final saved = await Navigator.of(context).push<PaperDocument>(
      MaterialPageRoute(
        builder: (_) => PageEditorScreen(
          repository: widget.repository,
          document: _document,
          strings: s,
        ),
      ),
    );
    if (saved != null) _message('editSaved');
  }

  Future<void> _markPages() async {
    if (_pageCount == 0 || _encrypted) return;
    await _savePage();
    if (!mounted) return;
    final saved = await Navigator.of(context).push<PaperDocument>(
      MaterialPageRoute(
        builder: (_) => MarkEditorScreen(
          repository: widget.repository,
          document: _document,
          strings: s,
          initialPage: _page,
        ),
      ),
    );
    if (saved != null) _message('editSaved');
  }

  Future<void> _openTools() async {
    if (_pageCount == 0 || _encrypted) return;
    final result = await showDocumentTools(
      context,
      repository: widget.repository,
      document: _document,
      strings: s,
    );
    if (result == null || !mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(result.message)));
  }

  void _setDrawing(bool on) {
    if (on && (_pageCount == 0 || _drawing)) return;
    setState(() {
      _drawing = on;
      _drawSession.clear();
      if (!on) _strokeHistory.clear();
      if (on) _focusMode = _barsHidden = _lineFocus = false;
    });
    if (on) _message('drawHint');
  }

  void _setLineFocus(bool on) {
    if (on && (_pageCount == 0 || !_controller.isReady)) return;
    if (on && _drawing) _setDrawing(false);
    setState(() {
      _lineFocus = on;
      if (on && _canHideBars) _barsHidden = true;
    });
  }

  void _zoom(Future<void> Function() zoom) {
    final lines = _lineLayer.currentState;
    unawaited(lines == null ? zoom() : lines.zoomAroundLine(zoom));
  }

  void _stepLine({required bool forward}) =>
      _lineLayer.currentState?.step(forward: forward);

  void _changeLineFocus({double? dimness, int? lineCount}) {
    final dark = _display.darkPages;
    setState(() {
      if (dimness != null) {
        dark ? _darkLineDimness = dimness : _lineDimness = dimness;
      }
      _focusLineCount = lineCount ?? _focusLineCount;
    });
    unawaited(
      _safely(
        () => widget.repository.setLineFocus(
          dimness: dark ? null : dimness,
          darkDimness: dark ? dimness : null,
          lineCount: lineCount,
        ),
      ),
    );
  }

  void _setPenColor(int color) {
    setState(() {
      _penColor = color;
      // New strokes in another colour belong to a new drawing.
      _drawSession.clear();
    });
    unawaited(_safely(() => widget.repository.setMarkColors(pen: color)));
  }

  Future<void> _chooseHighlightColor() async {
    final color = await showDialog<int>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s['highlightColor']),
        content: MarkColorPicker(
          selected: _highlightColor,
          onSelected: (c) => Navigator.pop(context, c),
          strings: s,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s['cancel']),
          ),
        ],
      ),
    );
    if (color == null || !mounted) return;
    setState(() => _highlightColor = color);
    await _safely(() => widget.repository.setMarkColors(highlight: color));
  }

  Future<void> _addStroke(int page, List<double> points) async {
    final InkStroke stroke;
    try {
      stroke = InkStroke(points);
    } on LibraryFormatException {
      return;
    }
    late String id;
    await _safely(
      () => _update((doc) {
        final sessionId = _drawSession[page];
        final index = sessionId == null
            ? -1
            : doc.notes.indexWhere((n) => n.id == sessionId);
        final notes = [...doc.notes];
        if (index >= 0 && notes[index].ink.length < 500) {
          id = sessionId!;
          notes[index] = notes[index].copyWith(
            ink: [...notes[index].ink, stroke],
          );
        } else {
          id = _noteId();
          notes.add(
            PaperNote(
              id: id,
              page: page,
              text: '',
              ink: [stroke],
              color: _penColor,
              createdAt: DateTime.now().toUtc(),
            ),
          );
        }
        return doc.copyWith(notes: notes);
      }),
    );
    if (!mounted) return;
    if (_document.notes.any((n) => n.id == id)) {
      setState(() {
        _drawSession[page] = id;
        _strokeHistory.add(id);
      });
    }
  }

  Future<void> _undoStroke() async {
    if (_strokeHistory.isEmpty) return;
    final id = _strokeHistory.removeLast();
    await _safely(
      () => _update((doc) {
        final notes = [...doc.notes];
        final index = notes.indexWhere((n) => n.id == id);
        if (index < 0) return doc;
        final ink = notes[index].ink;
        if (ink.length > 1) {
          notes[index] = notes[index].copyWith(
            ink: ink.sublist(0, ink.length - 1),
          );
        } else {
          notes.removeAt(index);
        }
        return doc.copyWith(notes: notes);
      }),
    );
    if (mounted) setState(() {});
  }

  /// Reads the PDF's own annotations once, when the notes list first shows.
  void _loadEmbedded() {
    if (_embeddedFor != _reload) {
      _embedded = null;
      _embeddedFor = _reload;
    }
    if (_embedded != null || _loadingEmbedded || !_controller.isReady) return;
    _loadingEmbedded = true;
    final reload = _reload;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      List<EmbeddedAnnotation> found;
      try {
        // A fresh copy: once the viewer has drawn a page, PDFium no longer
        // reports annotation colours. Protected files use the open document.
        found = await PdfAnnotationReader().readFile(
          widget.repository.documentFile(_document.id).path,
          fallback: _controller.document,
        );
      } catch (_) {
        found = const [];
      }
      _loadingEmbedded = false;
      if (!mounted || reload != _reload) return;
      setState(() => _embedded = found);
      _panelChanges.value++;
    });
  }

  /// Saves a copy with the notes written into the PDF: in the library or, where
  /// Save As can refuse to replace files, as a new file.
  Future<void> _saveWithHighlights() async {
    if (_savingHighlights || _pageCount == 0 || _encrypted) return;
    if (_document.notes.isEmpty) {
      _message('highlightsNone');
      return;
    }
    setState(() => _savingHighlights = true);
    try {
      final toFile = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(s['saveWithHighlights']),
          content: SingleChildScrollView(child: Text(s['highlightsDetail'])),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s['cancel']),
            ),
            if (ExclusivePdfSave.supported)
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(s['saveCopy']),
              ),
            FilledButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(s['highlightsToLibrary']),
            ),
          ],
        ),
      );
      if (toFile == null || !mounted) return;
      final document = _document;
      final title = editedTitle(document.title, s['highlightedSuffix']);
      if (!toFile) {
        await PdfAnnotationWriter().saveToLibrary(
          repository: widget.repository,
          document: document,
          title: title,
        );
        _message('highlightsSaved');
        return;
      }
      final target = await fs.getSaveLocation(
        suggestedName: '${DocumentShare.safeName(title)}.pdf',
      );
      if (target == null || !mounted) return;
      final bytes = await PdfAnnotationWriter().build(
        repository: widget.repository,
        document: document,
      );
      if (!mounted) return;
      await PageCopy.saveNewFile(
        path: target.path,
        bytes: bytes,
        libraryRoot: widget.repository.root,
      );
      _message('copyPagesDone');
    } catch (_) {
      _message('highlightsError');
    } finally {
      if (mounted) setState(() => _savingHighlights = false);
    }
  }

  Future<void> _copyPages() async {
    if (_copyingPages || _pageCount == 0) return;
    setState(() => _copyingPages = true);
    try {
      final request = await showDialog<PageCopyRequest>(
        context: context,
        builder: (_) =>
            PageCopyDialog(page: _page, pageCount: _pageCount, strings: s),
      );
      if (request == null || !mounted) return;
      final pages = PageCopy.validateSelection(request.pages, _pageCount);
      final target = await fs.getSaveLocation(suggestedName: 'pages-copy.pdf');
      if (target == null || !mounted) return;
      final bytes = await PageCopy().create(
        repository: widget.repository,
        document: _document,
        pages: pages,
        clockwiseQuarterTurns: request.clockwiseQuarterTurns,
      );
      if (!mounted) return;
      await PageCopy.saveNewFile(
        path: target.path,
        bytes: bytes,
        libraryRoot: widget.repository.root,
      );
      _message('copyPagesDone');
    } catch (_) {
      _message('copyPagesError');
    } finally {
      if (mounted) setState(() => _copyingPages = false);
    }
  }

  Future<void> _changeDisplay() async {
    final next = await showDialog<PageDisplay>(
      context: context,
      builder: (_) => PageDisplayDialog(initial: _display, strings: s),
    );
    if (next == null || !mounted || next == _display) return;
    final relayout = next.spread != _display.spread;
    setState(() => _display = next);
    _panelChanges.value++;
    if (relayout) _fitAfterLayout(_page);
    await _safely(
      () => widget.repository.setPageDisplay(
        spread: next.spread,
        darkPages: next.darkPages,
        highlightLinks: next.highlightLinks,
      ),
    );
  }

  /// Moves to [page]. In two-page view the whole pair is shown, because going
  /// to the page alone would zoom in until its neighbor is off screen.
  Future<void> _showPage(
    int page, {
    bool refit = false,
    PdfPageAnchor? anchor,
    Duration duration = const Duration(milliseconds: 200),
  }) async {
    if (!_controller.isReady) return;
    final lines = _lineLayer.currentState;
    if (lines != null && !refit && anchor == null) {
      if (await lines.showPage(page) || !mounted || !_controller.isReady) {
        return;
      }
    }
    if (_display.spread == PageSpread.single && !refit) {
      return _controller.goToPage(
        pageNumber: page,
        anchor: anchor,
        duration: duration,
      );
    }
    final layout = _controller.layout;
    final index = layout.spreadIndexOf(page);
    final bounds = index < 0
        ? layout.pageLayouts[page - 1]
        : layout.spreadBounds[index];
    // The full width keeps one zoom level for the cover and every pair.
    await _controller.goToArea(
      rect: Rect.fromLTWH(
        0,
        bounds.top - layout.margin - _barMargin.top,
        layout.documentSize.width,
        bounds.height + 2 * layout.margin + _barMargin.vertical,
      ),
      anchor: anchor ?? PdfPageAnchor.top,
      duration: duration,
    );
  }

  /// The zoom that suited the previous arrangement does not fit the new one.
  void _fitAfterLayout(
    int page, {
    Duration duration = const Duration(milliseconds: 200),
  }) => WidgetsBinding.instance.addPostFrameCallback((_) async {
    if (!mounted) return;
    if (_measureBars()) await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await _showPage(
      page,
      // The one-page view keeps the zoom the viewer opened with.
      refit: _display.spread != PageSpread.single || duration > Duration.zero,
      duration: duration,
    );
  });

  /// Room beyond the first and last page, in document units, so both can be
  /// scrolled clear of the floating bars.
  EdgeInsets get _barMargin => !_floatingBars || _fitZoom <= 0
      ? EdgeInsets.zero
      : EdgeInsets.only(
          top: kToolbarHeight / _fitZoom,
          bottom: _bottomBarHeight / _fitZoom,
        );

  /// Returns whether the bars or the page width changed.
  bool _measureBars() {
    if (!mounted || !_floatingBars) return false;
    final height = _bottomBarKey.currentContext?.size?.height ?? 0;
    final zoom = _controller.isReady
        ? _controller.viewSize.width / _controller.documentSize.width
        : _fitZoom;
    if ((height - _bottomBarHeight).abs() < 0.5 &&
        (zoom - _fitZoom).abs() < 0.001) {
      return false;
    }
    setState(() {
      _bottomBarHeight = height;
      _fitZoom = zoom;
    });
    return true;
  }

  Future<void> _showDestination(PdfDest? dest) async {
    if (dest == null || !_controller.isReady) return;
    final target = _controller.calcMatrixForDest(dest);
    // Whole-page destinations already leave room for the bars.
    if (!_floatingBars ||
        target == null ||
        dest.command == PdfDestCommand.fit ||
        dest.command == PdfDestCommand.fitB) {
      await _controller.goToDest(dest);
      await _lineLayer.currentState?.showPage(
        dest.pageNumber,
        from: _controller.visibleRect.top,
      );
      return;
    }
    target.yZoomed += kToolbarHeight;
    await _controller.goTo(
      _controller.calcMatrixForClampedToNearestBoundary(
        target,
        viewSize: _controller.viewSize,
      ),
    );
    if (mounted && _controller.isReady) {
      _controller.setCurrentPageNumber(dest.pageNumber);
      await _lineLayer.currentState?.showPage(
        dest.pageNumber,
        from:
            _controller.visibleRect.top +
            kToolbarHeight / _controller.currentZoom,
      );
    }
  }

  Future<void> _showMatch(
    PdfViewerController controller,
    PdfTextSearchResult match,
  ) async {
    final rect = controller.calcRectForRectInsidePage(
      pageNumber: match.pageNumber,
      rect: match.bounds,
    );
    final zoom = controller.currentZoom;
    await controller.ensureVisible(
      _floatingBars
          ? Rect.fromLTRB(
              rect.left,
              rect.top - kToolbarHeight / zoom,
              rect.right,
              rect.bottom + _bottomBarHeight / zoom,
            )
          : rect,
      margin: 50,
    );
    await _lineLayer.currentState?.showAt(match.pageNumber, match.bounds);
  }

  /// With the side panel open there is room for the bars, and hiding them
  /// would leave the panel without a way to close it.
  bool get _canHideBars =>
      _floatingBars &&
      !_drawing &&
      !(_panelVisible && MediaQuery.sizeOf(context).width >= 1000);

  void _hideBars() {
    if (!_barsHidden && _canHideBars) setState(() => _barsHidden = true);
  }

  void _viewMoved() {
    if (!_controller.isReady) return;
    final y = _controller.value.yZoomed, zoom = _controller.value.zoom;
    if (zoom != _movedZoom) {
      _scrolledAt = null;
    } else if (y != _movedY) {
      _scrolledAt = DateTime.now();
    }
    _movedY = y;
    _movedZoom = zoom;
  }

  /// A touch stops a page that is still gliding; that touch is not a tap.
  void _pointerDown(PointerDownEvent event) {
    final scrolledAt = _scrolledAt;
    _touchStoppedScroll =
        scrolledAt != null &&
        DateTime.now().difference(scrolledAt) <
            const Duration(milliseconds: 100);
    if (_touchStoppedScroll) _controller.stopInteractiveViewerAnimation();
  }

  void _dragStarted(ScaleStartDetails details) =>
      _dragStartY = _controller.value.yZoomed;

  void _dragUpdated(ScaleUpdateDetails details) {
    if (details.pointerCount == 1 &&
        (_controller.value.yZoomed - _dragStartY).abs() > 12) {
      _hideBars();
    }
  }

  /// Returns false so the viewer still clears a text selection.
  bool _tapped(
    BuildContext context,
    PdfViewerController controller,
    PdfViewerGeneralTapHandlerDetails details,
  ) {
    // Line focus has its own taps.
    if (_lineFocus || details.type != PdfViewerGeneralTapType.tap) return false;
    if (_touchStoppedScroll) {
      // The touch may have stopped the page past its end.
      unawaited(
        controller.goTo(
          controller.calcMatrixForClampedToNearestBoundary(
            controller.value,
            viewSize: controller.viewSize,
          ),
        ),
      );
    } else if (_selection.isEmpty && _canHideBars) {
      setState(() => _barsHidden = !_barsHidden);
    }
    return false;
  }

  /// The viewer would scroll with these keys.
  bool? _lineKey(
    PdfViewerKeyHandlerParams params,
    LogicalKeyboardKey key,
    bool isRealKeyPress,
  ) {
    if (key != LogicalKeyboardKey.arrowDown &&
        key != LogicalKeyboardKey.arrowUp) {
      return null;
    }
    _stepLine(forward: key == LogicalKeyboardKey.arrowDown);
    return true;
  }

  VoidCallback? _turnPage({required bool forward}) {
    final target = adjacentPage(
      _page,
      forward: forward,
      pageCount: _pageCount,
      spread: _display.spread,
    );
    if (target == null) return null;
    return () => unawaited(_showPage(target));
  }

  Future<void> _export() => _safely(() async {
    final text = AnnotationBundle(
      documentId: _document.id,
      notes: _document.notes,
      bookmarks: _document.bookmarks,
    ).encode();
    if (!ExclusiveFileSave.supported) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(s['export']),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(s['annotationsDetail']),
                const SizedBox(height: 12),
                SelectableText(text, textDirection: TextDirection.ltr),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(s['close']),
            ),
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: text));
                _message('copied');
              },
              child: Text(s['copy']),
            ),
          ],
        ),
      );
      return;
    }
    final target = await fs.getSaveLocation(
      suggestedName: '${_document.title}.paper.json',
      confirmButtonText: s['exportNewFile'],
    );
    if (target == null || !mounted) return;
    await ExclusiveFileSave.save(
      path: target.path,
      bytes: utf8.encode(text),
      libraryRoot: widget.repository.root,
      extension: '.json',
    );
    _message('exportComplete');
  }, error: 'exportError');
  Future<void> _importNotes() => _safely(() async {
    final file = await fs.openFile(
      acceptedTypeGroups: const [
        fs.XTypeGroup(
          label: 'JSON',
          extensions: ['json'],
          mimeTypes: ['application/json'],
          uniformTypeIdentifiers: ['public.json'],
        ),
      ],
    );
    if (file == null || !mounted) return;
    if (await file.length() > 5 * 1024 * 1024) {
      throw const LibraryFormatException('Too large.');
    }
    final bundle = AnnotationBundle.decode(await file.readAsString());
    if (!mounted || _closing) return;
    final state = await widget.repository.mergeAnnotations(
      _document.id,
      bundle,
      pageCount: _pageCount,
    );
    if (mounted) setState(() => _document = state.find(_document.id)!);
    if (mounted) _panelChanges.value++;
    if (mounted && _controller.isReady) _controller.invalidate();
    _message('importComplete');
  }, error: 'annotationsError');

  void _findText() {
    if (_focusMode || _barsHidden) {
      setState(() => _focusMode = _barsHidden = false);
    }
    _openPanel(0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocus.requestFocus();
    });
  }

  void _openPanel(int tab) {
    _tab = tab;
    if (MediaQuery.sizeOf(context).width >= 1000) {
      _setPanelVisible(true);
    } else {
      unawaited(
        _mobilePanel.show(
          () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            builder: (_) => ReaderPanelSheet(child: _panel()),
          ),
        ),
      );
    }
  }

  Widget _empty(String key) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Text(s[key], textAlign: TextAlign.center),
    ),
  );
  Iterable<({PdfOutlineNode node, int depth})> _flatten(
    List<PdfOutlineNode> nodes, [
    int depth = 0,
  ]) sync* {
    if (depth > 30) return;
    for (final node in nodes) {
      yield (node: node, depth: depth);
      yield* _flatten(node.children, depth + 1);
    }
  }

  Widget _panel() => ListenableBuilder(
    listenable: _panelChanges,
    builder: (_, _) => DefaultTabController(
      key: ValueKey(_tab),
      length: 5,
      initialIndex: _tab,
      child: Column(
        children: [
          TabBar(
            isScrollable: true,
            tabs: [
              Tab(icon: const Icon(Icons.search), text: s['search']),
              Tab(
                icon: const Icon(Icons.format_list_bulleted),
                text: s['outline'],
              ),
              Tab(
                icon: const Icon(Icons.bookmark_outline),
                text: s['bookmarks'],
              ),
              Tab(
                icon: const Icon(Icons.sticky_note_2_outlined),
                text: s['notes'],
              ),
              Tab(
                icon: const Icon(Icons.view_agenda_outlined),
                text: s['pageThumbnails'],
              ),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                _searchPanel(),
                _outline.isEmpty
                    ? _empty('noOutline')
                    : ListView(
                        children: [
                          for (final item in _flatten(_outline))
                            Padding(
                              padding: EdgeInsetsDirectional.only(
                                start: min(item.depth * 16.0, 120),
                              ),
                              child: ListTile(
                                title: Text(item.node.title),
                                onTap: item.node.dest == null
                                    ? null
                                    : () => _showDestination(item.node.dest),
                              ),
                            ),
                        ],
                      ),
                _document.bookmarks.isEmpty
                    ? _empty('noBookmarks')
                    : ListView(
                        children: [
                          for (final page in _document.bookmarks)
                            ListTile(
                              leading: const Icon(Icons.bookmark),
                              title: Text('${s['page']} $page'),
                              onTap: () => _showPage(page),
                              trailing: IconButton(
                                tooltip: s['unbookmark'],
                                icon: const Icon(Icons.close),
                                onPressed: () => _safely(
                                  () => _update(
                                    (d) => d.copyWith(
                                      bookmarks: d.bookmarks
                                          .where((p) => p != page)
                                          .toList(),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        s['annotationsDetail'],
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    if (_removedNote != null)
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          children: [
                            Expanded(child: Text(s['readerNoteRemoved'])),
                            TextButton(
                              onPressed: _undoingNote ? null : _undoNoteRemoval,
                              child: Text(s['readerUndo']),
                            ),
                          ],
                        ),
                      ),
                    Expanded(child: _notesList()),
                  ],
                ),
                if (_pageCount > 0 && _controller.isReady)
                  PageThumbnails(
                    pageCount: _pageCount,
                    currentPage: _page,
                    pageLabel: (page) => '${s['page']} $page',
                    previewBuilder: (page) => PdfPageView(
                      key: ValueKey((_reload, page)),
                      document: _controller.document,
                      pageNumber: page,
                      maximumDpi: 72,
                      darkMode: _display.darkPages
                          ? const PdfDarkModeSettings()
                          : null,
                    ),
                    onSelected: (page) => unawaited(_showPage(page)),
                  )
                else
                  _empty('opening'),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  /// The note's colour as a filled circle, with an icon that stays readable
  /// on it, so dark ink and light yellow both show in every theme.
  Widget _markIcon(IconData icon, int? color) {
    if (color == null) return Icon(icon);
    final fill = Color(0xFF000000 | color);
    final onFill = ThemeData.estimateBrightnessForColor(fill) == Brightness.dark
        ? Colors.white
        : Colors.black87;
    return CircleAvatar(
      radius: 18,
      backgroundColor: fill,
      child: Icon(icon, size: 20, color: onFill),
    );
  }

  Widget _notesList() {
    _loadEmbedded();
    final embedded = _embedded ?? const <EmbeddedAnnotation>[];
    if (_document.notes.isEmpty && embedded.isEmpty) {
      return _empty(_embedded == null ? 'opening' : 'noNotes');
    }
    return ListView(
      children: [
        for (final note in notesByPage(_document.notes))
          ListTile(
            isThreeLine: true,
            leading: _markIcon(
              note.isDrawing
                  ? Icons.draw_outlined
                  : note.boxes.isEmpty
                  ? Icons.sticky_note_2_outlined
                  : Icons.highlight,
              note.boxes.isEmpty && !note.isDrawing ? null : note.displayColor,
            ),
            title: Text('${s['page']} ${note.page}'),
            subtitle: Text(
              note.isDrawing && note.text.trim().isEmpty
                  ? s['drawingLabel']
                  : note.text,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: () => _showPage(note.page),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: s['readerEditNote'],
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => _editNote(note),
                ),
                IconButton(
                  tooltip: s['delete'],
                  icon: const Icon(Icons.close),
                  onPressed: () => _removeNote(note),
                ),
              ],
            ),
          ),
        if (embedded.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
            child: Text(
              s['inThisPdf'],
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              s['inThisPdfDetail'],
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          for (final item in embedded)
            ListTile(
              key: const Key('embedded-annotation'),
              leading: _markIcon(switch (item.kind) {
                EmbeddedKind.highlight => Icons.highlight,
                EmbeddedKind.underline => Icons.format_underlined,
                EmbeddedKind.strikeout => Icons.format_strikethrough,
                EmbeddedKind.squiggly => Icons.gesture,
                EmbeddedKind.note => Icons.comment_outlined,
                EmbeddedKind.drawing => Icons.draw_outlined,
              }, item.color),
              title: Text('${s['page']} ${item.page}'),
              subtitle: Text(
                item.label.trim().isEmpty ? s['drawingLabel'] : item.label,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => _showPage(item.page),
            ),
        ],
      ],
    );
  }

  Widget _searchPanel() => Column(
    children: [
      Padding(
        padding: const EdgeInsets.all(16),
        child: TextField(
          controller: _searchField,
          focusNode: _searchFocus,
          decoration: InputDecoration(
            labelText: s['searchHint'],
            prefixIcon: const Icon(Icons.search),
          ),
          onChanged: (v) {
            if (v.trim().isEmpty) {
              _searcher?.resetTextSearch();
            } else {
              _searcher?.startTextSearch(v, goToFirstMatch: true);
            }
          },
        ),
      ),
      if (_searcher?.isSearching ?? false)
        LinearProgressIndicator(value: _searcher?.searchProgress),
      Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton(
            tooltip: s['previous'],
            onPressed: (_searcher?.hasMatches ?? false)
                ? () => _searcher?.goToPrevMatch()
                : null,
            icon: const Icon(Icons.arrow_upward),
          ),
          Text(
            '${(_searcher?.currentIndex ?? -1) + 1} / ${_searcher?.matches.length ?? 0}',
          ),
          IconButton(
            tooltip: s['next'],
            onPressed: (_searcher?.hasMatches ?? false)
                ? () => _searcher?.goToNextMatch()
                : null,
            icon: const Icon(Icons.arrow_downward),
          ),
        ],
      ),
      Expanded(
        child: (_searcher?.matches.isEmpty ?? true)
            ? _empty(_searchField.text.isEmpty ? 'noSearch' : 'noResults')
            : ListView.builder(
                itemCount: _searcher!.matches.length,
                itemBuilder: (context, index) {
                  final match = _searcher!.matches[index];
                  return ListTile(
                    title: Text('${s['page']} ${match.pageNumber}'),
                    subtitle: Text(
                      match.contextText,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                    selected: index == _searcher!.currentIndex,
                    onTap: () => _searcher!.goToMatchOfIndex(index),
                  );
                },
              ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final ready = _pageCount > 0;
    final wide = MediaQuery.sizeOf(context).width >= 1000;
    final book = _document.bookmarks.contains(_page);
    final navigation = PageNavigation(
      page: _page,
      pageCount: _pageCount,
      strings: s,
      onPrevious: _turnPage(forward: false),
      onNext: _turnPage(forward: true),
      onChoose: ready ? _goTo : null,
    );
    final appBar = AppBar(
      title: Text(
        _document.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      actions: [
        IconButton(
          tooltip: '${s['search']} (Ctrl+F / ⌘F)',
          onPressed: ready ? _findText : null,
          icon: const Icon(Icons.search),
        ),
        IconButton(
          tooltip: book ? s['unbookmark'] : s['bookmark'],
          onPressed: ready ? _bookmark : null,
          icon: Icon(book ? Icons.bookmark : Icons.bookmark_outline),
        ),
        for (final tool
            in _tools
                .where((tool) => (_pinnedTools & tool.bit) != 0)
                .take(wide ? 3 : 1))
          IconButton(
            tooltip: s[tool.label],
            onPressed: _toolEnabled(tool) ? () => _selectTool(tool.id) : null,
            icon: Icon(tool.icon),
          ),
        PopupMenuButton<String>(
          tooltip: s['tools'],
          enabled: ready,
          onSelected: _selectTool,
          itemBuilder: (_) => [
            PopupMenuItem<String>(
              enabled: false,
              child: Text(s['readingTools']),
            ),
            for (final tool in _tools.where((tool) => tool.bit < 16))
              PopupMenuItem(
                value: tool.id,
                enabled: _toolEnabled(tool),
                child: _toolLabel(tool.icon, tool.label),
              ),
            const PopupMenuDivider(),
            PopupMenuItem<String>(enabled: false, child: Text(s['fileTools'])),
            for (final tool in _tools.where(
              (tool) => tool.bit >= 16 && tool.id != _lineFocusTool,
            ))
              PopupMenuItem(
                value: tool.id,
                enabled: _toolEnabled(tool),
                child: _toolLabel(tool.icon, tool.label),
              ),
            PopupMenuItem(
              value: 'draw',
              enabled: ready,
              child: _toolLabel(Icons.draw_outlined, 'draw'),
            ),
            PopupMenuItem(
              value: 'highlightColor',
              child: _toolLabel(Icons.palette_outlined, 'highlightColor'),
            ),
            if (Platform.isMacOS || Platform.isLinux)
              PopupMenuItem(
                value: 'copyPages',
                enabled: ready && !_copyingPages && !_encrypted,
                child: _toolLabel(Icons.copy_all_outlined, 'copyPages'),
              ),
            PopupMenuItem(
              value: 'mark',
              enabled: ready && !_encrypted,
              child: _toolLabel(Icons.edit_outlined, 'markEditor'),
            ),
            PopupMenuItem(
              value: 'pdfTools',
              enabled: ready && !_encrypted,
              child: _toolLabel(Icons.home_repair_service_outlined, 'pdfTools'),
            ),
            PopupMenuItem(
              value: 'editPages',
              enabled: ready && !_encrypted,
              child: _toolLabel(
                Icons.auto_awesome_motion_outlined,
                'editPages',
              ),
            ),
            PopupMenuItem(
              value: 'saveHighlights',
              enabled:
                  ready &&
                  !_encrypted &&
                  !_savingHighlights &&
                  _document.notes.isNotEmpty,
              child: _toolLabel(
                Icons.border_color_outlined,
                'saveWithHighlights',
              ),
            ),
            const PopupMenuDivider(),
            PopupMenuItem(
              value: 'display',
              enabled: _pinsReady,
              child: _toolLabel(Icons.auto_stories_outlined, 'pageDisplay'),
            ),
            PopupMenuItem(
              value: _lineFocusTool,
              child: _toolLabel(
                _lineFocus ? Icons.check : Icons.line_weight,
                'lineFocus',
              ),
            ),
            PopupMenuItem(
              value: 'focus',
              child: _toolLabel(Icons.fullscreen, 'readerFocusMode'),
            ),
            PopupMenuItem(
              value: 'customize',
              enabled: _pinsReady && !_customizing,
              child: _toolLabel(Icons.push_pin_outlined, 'toolbarCustomize'),
            ),
            PopupMenuItem(
              value: 'info',
              child: _toolLabel(Icons.info_outline, 'limitations'),
            ),
          ],
        ),
      ],
    );
    final viewer = Stack(
      children: [
        Positioned.fill(
          child: Listener(
            onPointerDown: _floatingBars ? _pointerDown : null,
            child: PdfViewer.file(
              widget.repository.documentFile(_document.id).path,
              key: ValueKey('${_document.id}-$_reload'),
              controller: _controller,
              initialPageNumber: _page,
              passwordProvider: _password,
              params: PdfViewerParams(
                onViewerReady: _ready,
                // While drawing, one finger draws; two still zoom.
                panEnabled: !_drawing,
                pageOverlaysBuilder: _drawing
                    ? (context, pageRect, page) => [
                        InkPageOverlay(
                          page: page,
                          color: _penColor,
                          onStroke: (points) =>
                              unawaited(_addStroke(page.pageNumber, points)),
                        ),
                      ]
                    : null,
                layoutStrategy: switch (_display.spread) {
                  PageSpread.single => const SequentialPagesLayout(),
                  PageSpread.facing => const FacingPagesLayout(),
                  PageSpread.facingRightToLeft => const FacingPagesLayout(
                    rightToLeft: true,
                  ),
                },
                darkMode: _display.darkPages
                    ? const PdfDarkModeSettings()
                    : null,
                customizeContextMenuItems: (params, items) =>
                    appendSelectionActions(
                      items,
                      enabled:
                          params.isTextSelectionEnabled &&
                          params.textSelectionDelegate.isCopyAllowed &&
                          params.textSelectionDelegate.hasSelectedText,
                      highlightLabel: s['selectionLocalHighlight'],
                      noteLabel: s['selectionLocalNote'],
                      onHighlight: () => unawaited(
                        _annotateSelection(params, highlight: true),
                      ),
                      onNote: () => unawaited(
                        _annotateSelection(params, highlight: false),
                      ),
                    ),
                onPageChanged: _pageChanged,
                boundaryMargin: _floatingBars ? _barMargin : null,
                // The viewer's own glide ends after about a page.
                scrollPhysics: !_floatingBars
                    ? null
                    : UnevenMarginScrollPhysics(
                        bottomToTop: _bottomBarHeight / kToolbarHeight,
                        parent: defaultTargetPlatform == TargetPlatform.android
                            ? const FixedOverscrollPhysics()
                            : const BouncingScrollPhysics(),
                      ),
                onInteractionStart: _floatingBars ? _dragStarted : null,
                onInteractionUpdate: _floatingBars ? _dragUpdated : null,
                onGeneralTap: _floatingBars ? _tapped : null,
                onKey: _lineFocus ? _lineKey : null,
                backgroundColor: Theme.of(context)
                    .colorScheme
                    .surfaceContainerHighest,
                linkHandlerParams: PdfLinkHandlerParams(
                  onLinkTap: (link) {
                    // Taps move the clear line, so links wait.
                    if (!_lineFocus) unawaited(_link(link));
                  },
                  customPainter: _display.highlightLinks
                      ? paintRealLinks
                      : _paintNoLinks,
                ),
                textSelectionParams: PdfTextSelectionParams(
                  enabled: !_drawing,
                  onTextSelectionChange: (selection) async {
                    final version = ++_selectionVersion;
                    final ranges = await selection.getSelectedTextRanges();
                    if (mounted && version == _selectionVersion) {
                      _selection = ranges;
                    }
                  },
                ),
                pagePaintCallbacks: [
                  if (_searcher != null) _searcher!.pageTextMatchPaintCallback,
                  _paintNotes,
                ],
                errorBannerBuilder: (context, error, stack, ref) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(s['loadFailed'], textAlign: TextAlign.center),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: () => setState(() {
                            _pageCount = 0;
                            _reload++;
                          }),
                          child: Text(s['retry']),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (_lineFocus && ready && _controller.isReady)
          Positioned.fill(
            child: LineFocusLayer(
              key: _lineLayer,
              controller: _controller,
              strings: s,
              dimness: _display.darkPages ? _darkLineDimness : _lineDimness,
              lineCount: _focusLineCount,
              rtl:
                  s.isArabic || _display.spread == PageSpread.facingRightToLeft,
              hasSelection: () => _selection.isNotEmpty,
              topInset: _floatingBars && !(_barsHidden && _canHideBars)
                  ? kToolbarHeight
                  : 0,
              onMiddleTap: () {
                if (_canHideBars) setState(() => _barsHidden = !_barsHidden);
              },
              onStep: _hideBars,
              onSettings: _changeLineFocus,
              onClose: () => _setLineFocus(false),
            ),
          ),
        if (ready && _controller.isReady)
          Positioned.fill(
            child: ReaderScrollHandle(
              key: ValueKey('scroll-${_document.id}-$_reload'),
              controller: _controller,
              page: _page,
              pageCount: _pageCount,
              topInset: _floatingBars ? kToolbarHeight : 0,
              bottomInset: _bottomBarHeight,
              onDragStart: _hideBars,
            ),
          ),
      ],
    );
    final bottomBar = SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!wide) navigation,
            if (_drawing)
              DrawToolbar(
                color: _penColor,
                onColor: _setPenColor,
                canUndo: _strokeHistory.isNotEmpty && !_saving,
                onUndo: () => unawaited(_undoStroke()),
                onDone: () => _setDrawing(false),
                strings: s,
              )
            else
              Row(
                children: [
                  IconButton(
                    tooltip: wide
                        ? s[_panelVisible
                              ? 'readerHidePanel'
                              : 'readerShowPanel']
                        : s['notes'],
                    onPressed: ready
                        ? () {
                            if (wide) {
                              _setPanelVisible(!_panelVisible);
                            } else {
                              _openPanel(3);
                            }
                          }
                        : null,
                    icon: const Icon(Icons.view_sidebar_outlined),
                  ),
                  if (wide) Expanded(child: navigation) else const Spacer(),
                  IconButton(
                    tooltip: s['zoomOut'],
                    onPressed: ready ? () => _zoom(_controller.zoomDown) : null,
                    icon: const Icon(Icons.zoom_out),
                  ),
                  IconButton(
                    tooltip: s['zoomIn'],
                    onPressed: ready ? () => _zoom(_controller.zoomUp) : null,
                    icon: const Icon(Icons.zoom_in),
                  ),
                  IconButton(
                    tooltip: s['fit'],
                    onPressed: ready
                        ? () => _showPage(_page, anchor: PdfPageAnchor.all)
                        : null,
                    icon: const Icon(Icons.fit_screen),
                  ),
                  if (wide)
                    Text(
                      _saving ? s['saving'] : s['saved'],
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
          ],
        ),
      ),
    );
    if (_floatingBars) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _measureBars());
    }
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        if (_lineFocus) {
          _setLineFocus(false);
          return;
        }
        await _closeReader();
      },
      child: ReaderFocusFrame(
        focused: _focusMode,
        onRestore: () => setState(() => _focusMode = false),
        restoreLabel: s['readerShowControls'],
        onSearch: ready ? _findText : null,
        onLeaveLines: _lineFocus ? () => _setLineFocus(false) : null,
        onStepLine: _lineFocus ? _stepLine : null,
        child: _floatingBars
            ? _floatingScaffold(
                appBar: appBar,
                viewer: viewer,
                bottomBar: bottomBar,
                wide: wide,
              )
            : Scaffold(
                appBar: _focusMode ? null : appBar,
                body: Column(
                  children: [
                    if (_focusMode && _busy)
                      LinearProgressIndicator(semanticsLabel: s['saving']),
                    Expanded(
                      child: Row(
                        children: [
                          if (wide && _panelVisible && !_focusMode)
                            SizedBox(width: 360, child: _panel()),
                          if (wide && _panelVisible && !_focusMode)
                            const VerticalDivider(width: 1),
                          Expanded(child: viewer),
                        ],
                      ),
                    ),
                    if (!_focusMode) bottomBar,
                  ],
                ),
              ),
      ),
    );
  }

  bool get _busy => _saving || _sharing || _printing || _copyingPages;

  /// The page fills the screen below the phone's status bar, and the reading
  /// controls slide over it.
  Widget _floatingScaffold({
    required Widget appBar,
    required Widget viewer,
    required Widget bottomBar,
    required bool wide,
  }) {
    final hidden = _barsHidden && _canHideBars;
    final theme = Theme.of(context);
    final status = MediaQuery.paddingOf(context).top;
    Widget bar({required bool top, required Widget child}) => IgnorePointer(
      ignoring: hidden,
      child: ExcludeFocus(
        excluding: hidden,
        child: ExcludeSemantics(
          excluding: hidden,
          child: AnimatedSlide(
            offset: Offset(0, hidden ? (top ? -1 : 1) : 0),
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
            child: child,
          ),
        ),
      ),
    );
    return Scaffold(
      body: Stack(
        children: [
          Positioned.fill(
            top: status,
            child: Row(
              children: [
                if (wide && _panelVisible) ...[
                  Padding(
                    padding: EdgeInsets.only(
                      top: kToolbarHeight,
                      bottom: _bottomBarHeight,
                    ),
                    child: SizedBox(width: 360, child: _panel()),
                  ),
                  const VerticalDivider(width: 1),
                ],
                Expanded(child: viewer),
              ],
            ),
          ),
          Positioned(
            top: status,
            left: 0,
            right: 0,
            height: kToolbarHeight,
            child: bar(
              top: true,
              child: MediaQuery.removePadding(
                context: context,
                removeTop: true,
                child: appBar,
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: bar(
              top: false,
              child: Material(
                key: _bottomBarKey,
                color: theme.scaffoldBackgroundColor,
                child: bottomBar,
              ),
            ),
          ),
          // Keeps the phone's clock readable, and covers the bar sliding away.
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: status,
            child: AnnotatedRegion<SystemUiOverlayStyle>(
              value: theme.brightness == Brightness.dark
                  ? SystemUiOverlayStyle.light
                  : SystemUiOverlayStyle.dark,
              child: ColoredBox(
                color:
                    theme.appBarTheme.backgroundColor ??
                    theme.colorScheme.surface,
              ),
            ),
          ),
          if (hidden && _busy)
            Positioned(
              top: status,
              left: 0,
              right: 0,
              child: LinearProgressIndicator(semanticsLabel: s['saving']),
            ),
        ],
      ),
    );
  }
}

/// Without a painter of its own the viewer tints links itself.
void _paintNoLinks(
  Canvas canvas,
  Rect pageRect,
  PdfPage page,
  List<PdfLink> links,
) {}

/// pdfrx reports every annotation with a comment as a "link". Only tint real
/// links (a web address or a jump inside the PDF), so highlights, drawings and
/// notes keep their own look.
void paintRealLinks(
  Canvas canvas,
  Rect pageRect,
  PdfPage page,
  List<PdfLink> links,
) {
  final paint = Paint()..color = const Color(0x322196F3);
  for (final link in links) {
    if (link.url == null && link.dest == null) continue;
    for (final rect in link.rects) {
      canvas.drawRect(
        rect.toRectInDocument(page: page, pageRect: pageRect),
        paint,
      );
    }
  }
}

const _lineFocusTool = 'lineFocus';

String _noteId() =>
    '${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(0x7fffffff)}';

class _ReaderTool {
  const _ReaderTool(this.id, this.label, this.icon, this.bit);
  final String id, label;
  final IconData icon;
  final int bit;
}
