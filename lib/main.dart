import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:offline_document_viewer/offline_document_viewer.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import 'samples.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _clearStaleViewerCache();
  runApp(const DocReaderApp());
}

/// The Office viewer caches a per-document workspace and reuses it whenever
/// viewer.html exists. Workspaces created by the broken early builds
/// (setState loop / WebView stack overflow) are incomplete, so those
/// documents stayed on the loader forever even after the fixes. Clear the
/// cache once per app version so every document gets a fresh workspace.
Future<void> _clearStaleViewerCache() async {
  const markerName = 'viewer_cache_cleared_1_1_1';
  try {
    final cache = await getApplicationCacheDirectory();
    final marker = File('${cache.path}/$markerName');
    if (marker.existsSync()) return;
    final workspaces = Directory('${cache.path}/odv_workspaces');
    if (workspaces.existsSync()) {
      await workspaces.delete(recursive: true);
    }
    await marker.writeAsString('done');
  } catch (_) {
    // Cache clearing is best-effort; never block app startup.
  }
}

/// Extensions DocReader can open. Office/PDF formats are rendered by the
/// bundled offline engines; plain-text formats use the built-in reader.
const Set<String> supportedExtensions = <String>{
  'pdf',
  'doc',
  'docx',
  'docm',
  'ppt',
  'pptx',
  'pptm',
  'xls',
  'xlsx',
  'xlsm',
  'csv',
  'tsv',
  'rtf',
  'txt',
  'md',
  'log',
  'json',
};

const Set<String> textExtensions = <String>{'txt', 'md', 'log', 'json'};

String extensionOf(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0 || dot == name.length - 1) return '';
  return name.substring(dot + 1).toLowerCase();
}

bool isSupported(String name) =>
    supportedExtensions.contains(extensionOf(name));

String formatLabel(String name) {
  switch (extensionOf(name)) {
    case 'pdf':
      return 'PDF';
    case 'doc':
    case 'docx':
    case 'docm':
      return 'Word';
    case 'ppt':
    case 'pptx':
    case 'pptm':
      return 'Slides';
    case 'xls':
    case 'xlsx':
    case 'xlsm':
      return 'Excel';
    case 'csv':
    case 'tsv':
      return 'CSV';
    case 'rtf':
      return 'RTF';
    default:
      return 'Text';
  }
}

Color formatColor(String name) {
  switch (formatLabel(name)) {
    case 'PDF':
      return const Color(0xFFD32F2F);
    case 'Word':
      return const Color(0xFF1565C0);
    case 'Slides':
      return const Color(0xFFEF6C00);
    case 'Excel':
      return const Color(0xFF2E7D32);
    case 'CSV':
      return const Color(0xFF00838F);
    case 'RTF':
      return const Color(0xFF6A1B9A);
    default:
      return const Color(0xFF546E7A);
  }
}

String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}

String relativeDate(int milliseconds) {
  final then = DateTime.fromMillisecondsSinceEpoch(milliseconds);
  final now = DateTime.now();
  final diff = now.difference(then);
  if (diff.inMinutes < 1) return 'just now';
  if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
  if (diff.inHours < 24 && then.day == now.day) {
    return '${diff.inHours} h ago';
  }
  if (diff.inDays < 7) return '${diff.inDays} d ago';
  return '${then.day}/${then.month}/${then.year}';
}

/// One document in the library. The file itself lives in the app's
/// private storage (copied in by the native side), so it stays readable
/// offline even after the original app's temporary permission expires.
class DocumentEntry {
  DocumentEntry({
    required this.path,
    required this.name,
    required this.size,
    required this.lastOpenedMs,
    this.favorite = false,
    this.lastPosition = 0,
  });

  factory DocumentEntry.fromJson(Map<String, dynamic> json) => DocumentEntry(
        path: json['path'] as String,
        name: json['name'] as String,
        size: (json['size'] as num?)?.toInt() ?? 0,
        lastOpenedMs: (json['lastOpenedMs'] as num?)?.toInt() ?? 0,
        favorite: json['favorite'] as bool? ?? false,
        lastPosition: (json['lastPosition'] as num?)?.toInt() ?? 0,
      );

  final String path;
  final String name;
  final int size;
  int lastOpenedMs;
  bool favorite;
  int lastPosition;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'path': path,
        'name': name,
        'size': size,
        'lastOpenedMs': lastOpenedMs,
        'favorite': favorite,
        'lastPosition': lastPosition,
      };
}

/// Bridge to MainActivity.kt: picker, share sheet, state persistence.
class NativeBridge {
  static const MethodChannel _channel = MethodChannel('doc_reader/native');

  static void setOpenedDocumentHandler(
    void Function(Map<dynamic, dynamic> document) handler,
  ) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openedDocument' && call.arguments is Map) {
        handler(call.arguments as Map<dynamic, dynamic>);
      }
    });
  }

  static Future<List<Map<dynamic, dynamic>>> pickDocuments() async {
    final result = await _channel.invokeListMethod<dynamic>('pickDocuments');
    return (result ?? const <dynamic>[])
        .whereType<Map<dynamic, dynamic>>()
        .toList();
  }

  static Future<Map<dynamic, dynamic>?> initialDocument() async {
    final result =
        await _channel.invokeMapMethod<dynamic, dynamic>('getInitialDocument');
    return result;
  }

  static Future<Map<dynamic, dynamic>?> saveSample(
    String name,
    String base64Content,
  ) async {
    return _channel.invokeMapMethod<dynamic, dynamic>(
      'saveSample',
      <String, String>{'name': name, 'base64': base64Content},
    );
  }

  static Future<String?> getState() =>
      _channel.invokeMethod<String>('getState');

  static Future<void> setState(String value) =>
      _channel.invokeMethod<void>('setState', <String, String>{'value': value});

  static Future<void> shareDocument(String path) => _channel.invokeMethod<void>(
        'shareDocument',
        <String, String>{'path': path},
      );

  static Future<void> deleteDocument(String path) async {
    try {
      await _channel.invokeMethod<void>(
        'deleteDocument',
        <String, String>{'path': path},
      );
    } catch (_) {
      // Deleting the private copy is best-effort.
    }
  }
}

/// Library state: recents, favourites, reading positions and theme.
/// Persisted as one JSON string through the native side, so the app
/// needs no extra storage plugin.
class LibraryStore extends ChangeNotifier {
  List<DocumentEntry> entries = <DocumentEntry>[];
  ThemeMode themeMode = ThemeMode.system;
  bool loaded = false;

  Future<void> load() async {
    try {
      final raw = await NativeBridge.getState();
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as Map<String, dynamic>;
        entries = ((decoded['documents'] as List<dynamic>?) ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(DocumentEntry.fromJson)
            .where((entry) => File(entry.path).existsSync())
            .toList();
        themeMode = switch (decoded['theme'] as String?) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        };
      }
    } catch (_) {
      // Corrupt state should never block opening the app.
      entries = <DocumentEntry>[];
    }
    _sort();
    loaded = true;
    notifyListeners();
  }

  void _sort() {
    entries.sort((a, b) => b.lastOpenedMs.compareTo(a.lastOpenedMs));
  }

  Future<void> _save() async {
    final raw = jsonEncode(<String, dynamic>{
      'documents': entries.map((entry) => entry.toJson()).toList(),
      'theme': switch (themeMode) {
        ThemeMode.light => 'light',
        ThemeMode.dark => 'dark',
        ThemeMode.system => 'system',
      },
    });
    try {
      await NativeBridge.setState(raw);
    } catch (_) {
      // Persistence is best-effort; the in-memory library still works.
    }
  }

  /// Adds a freshly imported document, or refreshes the existing entry
  /// when the same file (same name and size) is imported again.
  DocumentEntry addImported(Map<dynamic, dynamic> document) {
    final path = document['path'] as String;
    final name = document['name'] as String;
    final size = (document['size'] as num?)?.toInt() ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;

    for (final entry in entries) {
      if (entry.path == path) {
        entry.lastOpenedMs = now;
        _sort();
        notifyListeners();
        unawaited(_save());
        return entry;
      }
    }
    final duplicateIndex =
        entries.indexWhere((entry) => entry.name == name && entry.size == size);
    if (duplicateIndex >= 0) {
      final old = entries.removeAt(duplicateIndex);
      unawaited(NativeBridge.deleteDocument(old.path));
      final entry = DocumentEntry(
        path: path,
        name: name,
        size: size,
        lastOpenedMs: now,
        favorite: old.favorite,
        lastPosition: old.lastPosition,
      );
      entries.add(entry);
      _sort();
      notifyListeners();
      unawaited(_save());
      return entry;
    }
    final entry = DocumentEntry(
      path: path,
      name: name,
      size: size,
      lastOpenedMs: now,
    );
    entries.add(entry);
    _sort();
    notifyListeners();
    unawaited(_save());
    return entry;
  }

  void touch(DocumentEntry entry) {
    entry.lastOpenedMs = DateTime.now().millisecondsSinceEpoch;
    _sort();
    notifyListeners();
    unawaited(_save());
  }

  void toggleFavorite(DocumentEntry entry) {
    entry.favorite = !entry.favorite;
    notifyListeners();
    unawaited(_save());
  }

  void updatePosition(DocumentEntry entry, int position) {
    if (entry.lastPosition == position) return;
    entry.lastPosition = position;
    unawaited(_save());
  }

  Future<void> remove(DocumentEntry entry) async {
    entries.remove(entry);
    notifyListeners();
    await _save();
    await NativeBridge.deleteDocument(entry.path);
  }

  void cycleTheme() {
    themeMode = switch (themeMode) {
      ThemeMode.system => ThemeMode.light,
      ThemeMode.light => ThemeMode.dark,
      ThemeMode.dark => ThemeMode.system,
    };
    notifyListeners();
    unawaited(_save());
  }
}

class DocReaderApp extends StatefulWidget {
  const DocReaderApp({super.key});

  @override
  State<DocReaderApp> createState() => _DocReaderAppState();
}

class _DocReaderAppState extends State<DocReaderApp> {
  final LibraryStore _store = LibraryStore();

  @override
  void initState() {
    super.initState();
    unawaited(_store.load());
  }

  @override
  void dispose() {
    _store.dispose();
    super.dispose();
  }

  ThemeData _theme(Brightness brightness) {
    final scheme = ColorScheme.fromSeed(
      seedColor: const Color(0xFF0F5E68),
      brightness: brightness,
    );
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      appBarTheme: const AppBarTheme(centerTitle: false),
      cardTheme: CardThemeData(
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _store,
      builder: (context, _) => MaterialApp(
        title: 'DocReader',
        debugShowCheckedModeBanner: false,
        theme: _theme(Brightness.light),
        darkTheme: _theme(Brightness.dark),
        themeMode: _store.themeMode,
        home: HomeScreen(store: _store),
      ),
    );
  }
}

class SampleDocument {
  const SampleDocument(this.name, this.description, this.base64Content);
  final String name;
  final String description;
  final String base64Content;
}

const List<SampleDocument> sampleDocuments = <SampleDocument>[
  SampleDocument(
    'Welcome to DocReader.pdf',
    'PDF sample',
    samplePdfBase64,
  ),
  SampleDocument(
    'Sample Word Document.docx',
    'Word sample',
    sampleDocxBase64,
  ),
  SampleDocument(
    'Sample Presentation.pptx',
    'PowerPoint sample',
    samplePptxBase64,
  ),
  SampleDocument(
    'Sample Spreadsheet.xlsx',
    'Excel sample',
    sampleXlsxBase64,
  ),
];

class HomeScreen extends StatefulWidget {
  const HomeScreen({required this.store, super.key});

  final LibraryStore store;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  String _query = '';
  String _filter = 'All';
  bool _picking = false;

  static const List<String> _filters = <String>[
    'All',
    'Favourites',
    'PDF',
    'Word',
    'Slides',
    'Excel',
    'Text',
  ];

  @override
  void initState() {
    super.initState();
    NativeBridge.setOpenedDocumentHandler(_openImported);
    unawaited(_checkInitialDocument());
  }

  Future<void> _checkInitialDocument() async {
    try {
      final document = await NativeBridge.initialDocument();
      if (document != null && mounted) _openImported(document);
    } catch (_) {
      // Launched normally, without a document.
    }
  }

  void _openImported(Map<dynamic, dynamic> document) {
    final name = document['name'] as String? ?? '';
    if (!isSupported(name)) {
      _showMessage('DocReader cannot open .$name files yet.');
      return;
    }
    final entry = widget.store.addImported(document);
    unawaited(_openEntry(entry));
  }

  Future<void> _pickDocuments() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final documents = await NativeBridge.pickDocuments();
      if (!mounted || documents.isEmpty) return;
      final supported = documents
          .where((doc) => isSupported(doc['name'] as String? ?? ''))
          .toList();
      if (supported.isEmpty) {
        _showMessage('That file type is not supported yet.');
        return;
      }
      DocumentEntry? first;
      for (final document in supported) {
        final entry = widget.store.addImported(document);
        first ??= entry;
      }
      if (supported.length > 1) {
        _showMessage('${supported.length} documents added to your library.');
      }
      if (first != null) await _openEntry(first);
    } on PlatformException catch (error) {
      _showMessage(error.message ?? 'Could not open the file picker.');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _openSample(SampleDocument sample) async {
    final document =
        await NativeBridge.saveSample(sample.name, sample.base64Content);
    if (!mounted) return;
    if (document == null) {
      _showMessage('Could not load the sample document.');
      return;
    }
    await _openEntry(widget.store.addImported(document));
  }

  Future<void> _openEntry(DocumentEntry entry) async {
    if (!File(entry.path).existsSync()) {
      _showMessage('This file is no longer available.');
      return;
    }
    widget.store.touch(entry);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => ViewerScreen(store: widget.store, entry: entry),
      ),
    );
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  List<DocumentEntry> get _visibleEntries {
    return widget.store.entries.where((entry) {
      final matchesQuery =
          entry.name.toLowerCase().contains(_query.trim().toLowerCase());
      final matchesFilter = switch (_filter) {
        'All' => true,
        'Favourites' => entry.favorite,
        'Text' => textExtensions.contains(extensionOf(entry.name)) ||
            formatLabel(entry.name) == 'Text',
        _ => formatLabel(entry.name) == _filter,
      };
      return matchesQuery && matchesFilter;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.store,
      builder: (context, _) {
        final entries = _visibleEntries;
        return Scaffold(
          appBar: AppBar(
            title: const Text('DocReader'),
            actions: <Widget>[
              IconButton(
                tooltip: 'Theme: ${widget.store.themeMode.name}',
                icon: Icon(
                  switch (widget.store.themeMode) {
                    ThemeMode.system => Icons.brightness_auto_outlined,
                    ThemeMode.light => Icons.light_mode_outlined,
                    ThemeMode.dark => Icons.dark_mode_outlined,
                  },
                ),
                onPressed: widget.store.cycleTheme,
              ),
              IconButton(
                tooltip: 'About DocReader',
                icon: const Icon(Icons.info_outline),
                onPressed: _showAbout,
              ),
            ],
          ),
          floatingActionButton: FloatingActionButton.extended(
            onPressed: _picking ? null : _pickDocuments,
            icon: _picking
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.folder_open_outlined),
            label: const Text('Open document'),
          ),
          body: !widget.store.loaded
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
                  children: <Widget>[
                    Text(
                      'Your offline library',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'PDF, Word, PowerPoint, Excel and text — opened '
                      'entirely on this phone. No internet, no account.',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                    const SizedBox(height: 16),
                    SearchBar(
                      hintText: 'Search your documents',
                      leading: const Icon(Icons.search),
                      elevation: const WidgetStatePropertyAll<double>(0),
                      onChanged: (value) => setState(() => _query = value),
                    ),
                    const SizedBox(height: 12),
                    SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: <Widget>[
                          for (final filter in _filters)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: ChoiceChip(
                                label: Text(filter),
                                selected: _filter == filter,
                                onSelected: (_) =>
                                    setState(() => _filter = filter),
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (entries.isEmpty)
                      _emptyState(context)
                    else
                      for (final entry in entries) _documentCard(entry),
                    const SizedBox(height: 24),
                    Text(
                      'Try a sample',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    for (final sample in sampleDocuments)
                      Card(
                        child: ListTile(
                          leading: _FormatBadge(name: sample.name),
                          title: Text(sample.name),
                          subtitle: Text(sample.description),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => unawaited(_openSample(sample)),
                        ),
                      ),
                  ],
                ),
        );
      },
    );
  }

  Widget _emptyState(BuildContext context) {
    final hasDocuments = widget.store.entries.isNotEmpty;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          children: <Widget>[
            Icon(
              hasDocuments
                  ? Icons.search_off_outlined
                  : Icons.description_outlined,
              size: 48,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text(
              hasDocuments ? 'No documents match' : 'No documents yet',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 6),
            Text(
              hasDocuments
                  ? 'Try a different search or filter.'
                  : 'Tap “Open document”, or open a PDF or Office file '
                      'from WhatsApp, Gmail or your file manager and '
                      'choose DocReader.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _documentCard(DocumentEntry entry) {
    return Card(
      child: ListTile(
        leading: _FormatBadge(name: entry.name),
        title: Text(
          entry.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          '${formatLabel(entry.name)} • ${formatBytes(entry.size)} • '
          '${relativeDate(entry.lastOpenedMs)}',
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            IconButton(
              tooltip: entry.favorite ? 'Remove favourite' : 'Favourite',
              icon: Icon(
                entry.favorite ? Icons.star : Icons.star_border,
                color: entry.favorite ? Colors.amber.shade700 : null,
              ),
              onPressed: () => widget.store.toggleFavorite(entry),
            ),
            PopupMenuButton<String>(
              onSelected: (action) => unawaited(_entryAction(action, entry)),
              itemBuilder: (context) => const <PopupMenuEntry<String>>[
                PopupMenuItem<String>(value: 'open', child: Text('Open')),
                PopupMenuItem<String>(value: 'share', child: Text('Share')),
                PopupMenuItem<String>(
                  value: 'remove',
                  child: Text('Remove from library'),
                ),
              ],
            ),
          ],
        ),
        onTap: () => unawaited(_openEntry(entry)),
      ),
    );
  }

  Future<void> _entryAction(String action, DocumentEntry entry) async {
    switch (action) {
      case 'open':
        await _openEntry(entry);
      case 'share':
        try {
          await NativeBridge.shareDocument(entry.path);
        } on PlatformException catch (error) {
          _showMessage(error.message ?? 'Could not share this document.');
        }
      case 'remove':
        await widget.store.remove(entry);
        _showMessage('Removed “${entry.name}” from your library.');
    }
  }

  void _showAbout() {
    showAboutDialog(
      context: context,
      applicationName: 'DocReader',
      applicationVersion: '1.1.2',
      applicationLegalese:
          'Offline document reader. Documents are rendered on this '
          'device and never leave it.\n\n'
          'PDF is rendered with PDFium. Word, PowerPoint and Excel use '
          'bundled open-source engines, so very complex layouts may '
          'differ slightly from Microsoft Office. Older .doc and .ppt '
          'files are shown as text. Password-protected documents are '
          'detected but cannot be opened yet.',
    );
  }
}

class _FormatBadge extends StatelessWidget {
  const _FormatBadge({required this.name});

  final String name;

  @override
  Widget build(BuildContext context) {
    final color = formatColor(name);
    final extension = extensionOf(name).toUpperCase();
    return Container(
      width: 48,
      height: 48,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        extension.length > 4 ? extension.substring(0, 4) : extension,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

class ViewerScreen extends StatefulWidget {
  const ViewerScreen({required this.store, required this.entry, super.key});

  final LibraryStore store;
  final DocumentEntry entry;

  @override
  State<ViewerScreen> createState() => _ViewerScreenState();
}

class _ViewerScreenState extends State<ViewerScreen> {
  final DocumentViewController _controller = DocumentViewController();
  // Created once. DocumentView restarts loading whenever its source object
  // changes, and DocumentSource has no value equality — building a fresh
  // DocumentSource.file(...) on every rebuild made the viewer reset and
  // reload the document forever, stuck on "Opening document…".
  late final DocumentSource _source = DocumentSource.file(widget.entry.path);
  final TextEditingController _searchController = TextEditingController();
  bool _searching = false;
  // Position is tracked here, not read from the package controller: the
  // Office shells never report position on goto/scroll (except XLSX), so
  // reading controller.position made every "next" tap jump to unit 1 again.
  int _position = 0;
  int _pdfPageCount = 0;
  int _pdfSearchHits = 0;
  final PdfViewerController _pdfController = PdfViewerController();
  late final PdfTextSearcher _pdfSearcher = PdfTextSearcher(_pdfController);
  bool _restoredPosition = false;
  bool _rebuildQueued = false;
  Timer? _positionTimer;
  // Last controller values the UI actually displays. Notifications that
  // change none of these must not rebuild the screen.
  (DocumentViewStatus, DocumentInfo?, int, int)? _shownState;

  bool get _isText => textExtensions.contains(extensionOf(widget.entry.name));
  bool get _isPdf => extensionOf(widget.entry.name) == 'pdf';

  int get _unitCount {
    if (_isPdf) return _pdfPageCount;
    final info = _controller.info;
    if (info == null) return 0;
    // DOCX reports sections (usually 1) but goto jumps between headings,
    // so headings are the navigable units there.
    if (formatLabel(widget.entry.name) == 'Word' && info.outline.isNotEmpty) {
      return info.outline.length;
    }
    return info.unitCount;
  }

  Future<void> _goToUnit(int index) async {
    final count = _unitCount;
    if (count == 0) return;
    final target = index.clamp(0, count - 1);
    setState(() => _position = target);
    widget.store.updatePosition(widget.entry, target);
    if (_isPdf) {
      await _pdfController.goToPage(pageNumber: target + 1);
    } else {
      await _controller.goTo(target);
    }
  }

  @override
  void initState() {
    super.initState();
    _position = widget.entry.lastPosition;
    _controller.addListener(_onControllerChanged);
    _pdfSearcher.addListener(_onPdfSearchChanged);
  }

  @override
  void dispose() {
    _positionTimer?.cancel();
    _pdfSearcher.removeListener(_onPdfSearchChanged);
    _pdfSearcher.dispose();
    _controller.removeListener(_onControllerChanged);
    _controller.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    // DocumentView reports its status synchronously from initState, i.e.
    // while this screen is still building. Calling setState then throws
    // "setState() called during build" and, repeated on every status
    // change, floods the log and stalls opening. Defer the rebuild to
    // after the frame, coalesce bursts into one rebuild, and skip
    // notifications that change nothing the UI shows.
    final shown = (
      _controller.status,
      _controller.info,
      _controller.position,
      _controller.searchHits,
    );
    if (shown != _shownState && !_rebuildQueued) {
      _rebuildQueued = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _rebuildQueued = false;
        if (!mounted) return;
        _shownState = (
          _controller.status,
          _controller.info,
          _controller.position,
          _controller.searchHits,
        );
        setState(() {});
      });
    }
    // XLSX reports the active sheet; adopt it so the arrows stay in sync.
    if (formatLabel(widget.entry.name) == 'Excel' ||
        formatLabel(widget.entry.name) == 'CSV') {
      _position = _controller.position;
    }
    _positionTimer?.cancel();
    _positionTimer = Timer(const Duration(milliseconds: 600), () {
      widget.store.updatePosition(widget.entry, _position);
    });
  }

  void _onPdfSearchChanged() {
    if (!mounted) return;
    final hits = _pdfSearcher.matches.length;
    if (hits != _pdfSearchHits) {
      setState(() => _pdfSearchHits = hits);
    }
  }

  Future<void> _onReady(DocumentInfo info) async {
    if (_restoredPosition) return;
    _restoredPosition = true;
    final position = widget.entry.lastPosition;
    if (position > 0 && position < _unitCount) {
      await _goToUnit(position);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Continued from page ${position + 1}.')),
        );
      }
    }
  }

  String _failureMessage(DocumentFailure failure) {
    return switch (failure) {
      EncryptedDocumentFailure() =>
        'This document is password-protected. DocReader cannot open '
            'protected documents yet.',
      TooLargeFailure(:final sizeBytes) =>
        'This document is too large to open safely '
            '(${formatBytes(sizeBytes)}).',
      UnsupportedFormatFailure(:final extension) =>
        '.$extension files are not supported yet.',
      NotFoundFailure() => 'This file is no longer available.',
      CorruptDocumentFailure() =>
        'This document appears to be damaged or incomplete.',
      SuspiciousArchiveFailure() =>
        'This document was blocked because its contents look unsafe.',
      RendererFailure() =>
        'The document renderer stopped. Try opening it again.',
      UnexpectedFailure() => 'Something went wrong opening this document.',
    };
  }

  String get _unitLabel {
    return switch (formatLabel(widget.entry.name)) {
      'Slides' => 'Slide',
      'Excel' || 'CSV' => 'Sheet',
      'Word' => 'Section',
      _ => 'Page',
    };
  }

  @override
  Widget build(BuildContext context) {
    final info = _controller.info;
    final unitCount = _unitCount;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.entry.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: <Widget>[
          if (!_isText)
            IconButton(
              tooltip: 'Search in document',
              icon: const Icon(Icons.search),
              onPressed: () => setState(() {
                _searching = !_searching;
                if (!_searching) {
                  _searchController.clear();
                  if (_isPdf) {
                    _pdfSearcher.resetTextSearch();
                  } else {
                    unawaited(_controller.search(''));
                  }
                }
              }),
            ),
          AnimatedBuilder(
            animation: widget.store,
            builder: (context, _) => IconButton(
              tooltip: widget.entry.favorite ? 'Remove favourite' : 'Favourite',
              icon: Icon(
                widget.entry.favorite ? Icons.star : Icons.star_border,
                color: widget.entry.favorite ? Colors.amber.shade700 : null,
              ),
              onPressed: () => widget.store.toggleFavorite(widget.entry),
            ),
          ),
          IconButton(
            tooltip: 'Share',
            icon: const Icon(Icons.share_outlined),
            onPressed: () => unawaited(_share()),
          ),
        ],
        bottom: _searching && !_isText
            ? PreferredSize(
                preferredSize: const Size.fromHeight(64),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: TextField(
                    controller: _searchController,
                    autofocus: true,
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: 'Search in document',
                      prefixIcon: const Icon(Icons.search),
                      suffixText: _searchController.text.isEmpty
                          ? null
                          : '${_isPdf ? _pdfSearchHits : _controller.searchHits} found',
                      border: const OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (value) => () {
                      if (_isPdf) {
                        _pdfSearcher.startTextSearch(value.trim());
                      } else {
                        unawaited(_controller.search(value.trim()));
                      }
                    }(),
                  ),
                ),
              )
            : null,
      ),
      body: Column(
        children: <Widget>[
          if (extensionOf(widget.entry.name) == 'doc' ||
              extensionOf(widget.entry.name) == 'ppt')
            const _NoticeBar(
              icon: Icons.info_outline,
              text: 'Older Office format: shown as text, original layout '
                  'is not preserved.',
            ),
          if (info?.truncated ?? false)
            const _NoticeBar(
              icon: Icons.warning_amber_outlined,
              text: 'This spreadsheet is very large, so only the first '
                  'part is shown.',
            ),
          Expanded(
            child: _isText
                ? _TextDocumentView(entry: widget.entry)
                : _isPdf
                    ? PdfViewer.file(
                        widget.entry.path,
                        controller: _pdfController,
                        initialPageNumber: widget.entry.lastPosition + 1,
                        params: PdfViewerParams(
                          backgroundColor: Colors.white,
                          pagePaintCallbacks: <PdfViewerPagePaintCallback>[
                            _pdfSearcher.pageTextMatchPaintCallback,
                          ],
                          onViewerReady: (document, controller) {
                            if (mounted) {
                              setState(
                                () => _pdfPageCount = document.pages.length,
                              );
                            }
                          },
                          onPageChanged: (page) {
                            if (page != null && mounted) {
                              setState(() => _position = page - 1);
                              widget.store.updatePosition(
                                widget.entry,
                                page - 1,
                              );
                            }
                          },
                          loadingBannerBuilder: (context, downloaded, total) =>
                              const Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                CircularProgressIndicator(),
                                SizedBox(height: 16),
                                Text('Opening document…'),
                              ],
                            ),
                          ),
                          errorBannerBuilder:
                              (context, error, stackTrace, documentRef) =>
                                  Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                'This PDF could not be opened. It may be '
                                'password-protected or damaged.',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ),
                        ),
                      )
                    : DocumentView(
                        source: _source,
                        controller: _controller,
                        onReady: (info) => unawaited(_onReady(info)),
                        renderTimeout: const Duration(seconds: 90),
                        placeholderBuilder: (context) => const Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              CircularProgressIndicator(),
                              SizedBox(height: 16),
                              Text('Opening document…'),
                            ],
                          ),
                        ),
                        errorBuilder: (context, failure) => Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.error_outline,
                                  size: 48,
                                  color: Theme.of(context).colorScheme.error,
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  _failureMessage(failure),
                                  textAlign: TextAlign.center,
                                ),
                                if (failure is RendererFailure &&
                                    failure.detail != null) ...<Widget>[
                                  const SizedBox(height: 8),
                                  Text(
                                    failure.detail!,
                                    textAlign: TextAlign.center,
                                    style:
                                        Theme.of(context).textTheme.bodySmall,
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ),
          ),
        ],
      ),
      bottomNavigationBar: _isText || unitCount == 0
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  children: <Widget>[
                    IconButton(
                      tooltip: 'Outline',
                      icon: const Icon(Icons.list_outlined),
                      onPressed:
                          (info?.outline.isEmpty ?? true) ? null : _showOutline,
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Previous $_unitLabel',
                      icon: const Icon(Icons.chevron_left),
                      onPressed: _position <= 0
                          ? null
                          : () => unawaited(
                                _goToUnit(_position - 1),
                              ),
                    ),
                    TextButton(
                      onPressed: _showGoTo,
                      child: Text(
                        '$_unitLabel ${_position + 1} of $unitCount',
                      ),
                    ),
                    IconButton(
                      tooltip: 'Next $_unitLabel',
                      icon: const Icon(Icons.chevron_right),
                      onPressed: _position >= unitCount - 1
                          ? null
                          : () => unawaited(
                                _goToUnit(_position + 1),
                              ),
                    ),
                    const Spacer(),
                    const SizedBox(width: 48),
                  ],
                ),
              ),
            ),
    );
  }

  Future<void> _share() async {
    try {
      await NativeBridge.shareDocument(widget.entry.path);
    } on PlatformException catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error.message ?? 'Could not share this document.'),
        ),
      );
    }
  }

  void _showOutline() {
    final outline = _controller.info?.outline ?? const <String>[];
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (sheetContext) => ListView.builder(
          itemCount: outline.length,
          itemBuilder: (context, index) => ListTile(
            leading: Text('${index + 1}'),
            title: Text(outline[index]),
            onTap: () {
              Navigator.of(sheetContext).pop();
              unawaited(_goToUnit(index));
            },
          ),
        ),
      ),
    );
  }

  Future<void> _showGoTo() async {
    final unitCount = _unitCount;
    if (unitCount == 0) return;
    final controller = TextEditingController(
      text: '${_position + 1}',
    );
    final page = await showDialog<int>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Go to $_unitLabel'),
        content: TextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(hintText: '1 – $unitCount'),
          onSubmitted: (value) =>
              Navigator.of(dialogContext).pop(int.tryParse(value)),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.of(dialogContext).pop(int.tryParse(controller.text)),
            child: const Text('Go'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (page != null && page >= 1 && page <= unitCount) {
      await _goToUnit(page - 1);
    }
  }
}

class _NoticeBar extends StatelessWidget {
  const _NoticeBar({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      color: scheme.secondaryContainer,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 20, color: scheme.onSecondaryContainer),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: scheme.onSecondaryContainer),
            ),
          ),
        ],
      ),
    );
  }
}

/// Built-in reader for plain-text formats, with adjustable text size
/// and search highlighting.
class _TextDocumentView extends StatefulWidget {
  const _TextDocumentView({required this.entry});

  final DocumentEntry entry;

  @override
  State<_TextDocumentView> createState() => _TextDocumentViewState();
}

class _TextDocumentViewState extends State<_TextDocumentView> {
  static const int _maxBytes = 5 * 1024 * 1024;
  String? _text;
  String? _error;
  bool _truncated = false;
  double _fontSize = 16;
  String _query = '';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final file = File(widget.entry.path);
      final bytes = await file.readAsBytes();
      final shown =
          bytes.length > _maxBytes ? bytes.sublist(0, _maxBytes) : bytes;
      if (!mounted) return;
      setState(() {
        _truncated = bytes.length > _maxBytes;
        _text = utf8.decode(shown, allowMalformed: true);
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not read this file.');
    }
  }

  int get _hits {
    if (_query.isEmpty || _text == null) return 0;
    return _query.toLowerCase().allMatches(_text!.toLowerCase()).length;
  }

  TextSpan _highlighted(BuildContext context) {
    final text = _text ?? '';
    final base = TextStyle(fontSize: _fontSize, height: 1.5);
    if (_query.isEmpty) return TextSpan(text: text, style: base);
    final spans = <TextSpan>[];
    final lowerText = text.toLowerCase();
    final lowerQuery = _query.toLowerCase();
    var start = 0;
    while (true) {
      final index = lowerText.indexOf(lowerQuery, start);
      if (index < 0) {
        spans.add(TextSpan(text: text.substring(start), style: base));
        break;
      }
      if (index > start) {
        spans.add(TextSpan(text: text.substring(start, index), style: base));
      }
      spans.add(
        TextSpan(
          text: text.substring(index, index + _query.length),
          style: base.copyWith(
            backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      start = index + _query.length;
    }
    return TextSpan(children: spans);
  }

  @override
  Widget build(BuildContext context) {
    if (_error != null) return Center(child: Text(_error!));
    if (_text == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  decoration: InputDecoration(
                    hintText: 'Search in document',
                    prefixIcon: const Icon(Icons.search),
                    suffixText: _query.isEmpty ? null : '$_hits found',
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                  onChanged: (value) => setState(() => _query = value.trim()),
                ),
              ),
              IconButton(
                tooltip: 'Smaller text',
                icon: const Icon(Icons.text_decrease),
                onPressed: _fontSize <= 12
                    ? null
                    : () => setState(() => _fontSize -= 2),
              ),
              IconButton(
                tooltip: 'Larger text',
                icon: const Icon(Icons.text_increase),
                onPressed: _fontSize >= 28
                    ? null
                    : () => setState(() => _fontSize += 2),
              ),
            ],
          ),
        ),
        if (_truncated)
          const _NoticeBar(
            icon: Icons.warning_amber_outlined,
            text: 'This file is very large, so only the first part is shown.',
          ),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: SelectableText.rich(_highlighted(context)),
          ),
        ),
      ],
    );
  }
}
