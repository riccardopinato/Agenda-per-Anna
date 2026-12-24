part of '../../main.dart';

String _annaPhotoAltCopy(String code, String key) {
  const values = <String, Map<String, String>>{
    'title': {'it': 'Descrizione accessibile', 'en': 'Accessible description',
      'es': 'Descripción accesible', 'fr': 'Description accessible',
      'pt': 'Descrição acessível'},
    'hint': {'it': 'Descrivi la foto con parole tue (facoltativo)',
      'en': 'Describe the photo in your words (optional)',
      'es': 'Describe la foto con tus palabras (opcional)',
      'fr': 'Décris la photo avec tes propres mots (facultatif)',
      'pt': 'Descreve a foto por palavras tuas (opcional)'},
    'changed': {'it': 'La foto è cambiata. Riaprila.',
      'en': 'The photo changed. Open it again.',
      'es': 'La foto ha cambiado. Ábrela de nuevo.',
      'fr': 'La photo a changé. Ouvre-la de nouveau.',
      'pt': 'A foto mudou. Abre-a novamente.'},
    'failed': {'it': 'Salvataggio non riuscito. Riprova.',
      'en': 'Could not save. Try again.',
      'es': 'No se pudo guardar. Inténtalo de nuevo.',
      'fr': 'Enregistrement impossible. Réessaie.',
      'pt': 'Não foi possível guardar. Tenta novamente.'},
  };
  return values[key]?[code] ?? values[key]?['en'] ?? key;
}

/// CAP-0120 uses the existing DayJournal writer and verifies the exact source
/// after user confirmation. No extra database or automatic photo inference.
Future<bool> annaSavePhotoAltText(
  AgendaStore store, DateTime date, DiaryBlock source,
  String text, {
  required String? accountAtOpen,
}) async {
  if (source.type != DiaryBlockType.photo ||
      store.activeAccountId != accountAtOpen ||
      text.trim().characters.length > 500) {
    return false;
  }
  final currentDay = store.journal(date);
  final matches = currentDay.blocks
      .where((b) => b.id == source.id).toList(growable: false);
  if (matches.length != 1) return false;
  final current = matches.single;
  if (current.archived || current.type != DiaryBlockType.photo ||
      current.createdAt != source.createdAt ||
      current.mediaAssetId != source.mediaAssetId ||
      current.imageBase64 != source.imageBase64 ||
      current.text != source.text ||
      current.altText != source.altText) {
    return false;
  }
  final trimmed = text.trim();
  if (trimmed == current.altText) return true;
  final updated = [
    for (final block in currentDay.blocks)
      if (block.id == source.id) block.copyWith(altText: trimmed) else block,
  ];
  await store.saveJournal(date, currentDay.copyWith(blocks: updated));
  return true;
}

Future<void> _annaEditPhotoDescription(
  BuildContext context,
  AgendaStore store,
  DateTime date,
  DiaryBlock block,
) async {
  final language = AnnaStrings.of(context).languageCode;
  final account = store.activeAccountId;
  final controller = TextEditingController(text: block.altText);
  var saved = false;
  var saving = false;
  String? error;

  // Keep the draft and its editor open on write failures so it can be retried.
  await showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, updateDialog) => AlertDialog(
        title: Text(_annaPhotoAltCopy(language, 'title')),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const ValueKey('cap0120-photo-description'),
              controller: controller,
              autofocus: true,
              maxLines: 4,
              minLines: 2,
              maxLength: 500,
              decoration: InputDecoration(
                hintText: _annaPhotoAltCopy(language, 'hint'),
                border: const OutlineInputBorder(),
              ),
            ),
            if (error != null)
              Text(
                _annaPhotoAltCopy(language, error!),
                key: const ValueKey('cap0120-photo-save-error'),
                style: TextStyle(color: Theme.of(dialogContext).colorScheme.error),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: saving ? null : () => Navigator.pop(dialogContext),
            child: Text(AnnaStrings.of(dialogContext).cancel),
          ),
          FilledButton(
            onPressed: saving
                ? null
                : () async {
                    updateDialog(() {
                      saving = true;
                      error = null;
                    });
                    try {
                      final didSave = await annaSavePhotoAltText(
                        store,
                        date,
                        block,
                        controller.text,
                        accountAtOpen: account,
                      );
                      if (!dialogContext.mounted) return;
                      if (didSave) {
                        saved = true;
                        Navigator.pop(dialogContext);
                      } else {
                        updateDialog(() {
                          saving = false;
                          error = 'changed';
                        });
                      }
                    } catch (_) {
                      if (!dialogContext.mounted) return;
                      updateDialog(() {
                        saving = false;
                        error = 'failed';
                      });
                    }
                  },
            child: Text(AnnaStrings.of(dialogContext).save),
          ),
        ],
      ),
    ),
  );
  controller.dispose();
  if (saved && context.mounted) {
    // Close the photo viewer; it still holds the old immutable block snapshot.
    Navigator.pop(context);
  }
}

class DiaryPhotoViewerScreen extends StatelessWidget {
  final AgendaStore store;
  final DateTime date;
  final DiaryBlock block;

  const DiaryPhotoViewerScreen({
    super.key,
    required this.store,
    required this.date,
    required this.block,
  });

  @override
  Widget build(BuildContext context) {
    final dateLabel =
        _cap(DateFormat('EEEE d MMMM yyyy', AnnaStrings.intlLocale(context)).format(date));
    final imageFuture = _readDiaryMediaBytes(
      assetId: block.mediaAssetId,
      fallbackBase64: block.imageBase64,
    );

    final actionStyle = OutlinedButton.styleFrom(
      foregroundColor: Colors.white,
      side: const BorderSide(color: Colors.white38),
    );

    return DiaryPhotoViewerShell(
      title: dateLabel,
      image: Semantics(
        label: store.preferences.hideHomeDetails
            ? AnnaStrings.of(context).v100Photo
            : (block.altText.isNotEmpty ? block.altText :
              block.text.isNotEmpty ? block.text :
              AnnaStrings.of(context).v100Photo),
        image: true,
        child: Hero(
        tag: 'v108-photo-${block.id}',
        child: FutureBuilder<Uint8List?>(
          future: imageFuture,
          builder: (context, snapshot) => DiaryZoomableImage(
            bytes: snapshot.data,
            loading: snapshot.connectionState != ConnectionState.done,
          ),
        ),
        ),
      ),
      caption: block.text,
      appBarActions: [
        IconButton(
          key: const ValueKey('cap0120-edit-photo-description'),
          tooltip: _annaPhotoAltCopy(
            AnnaStrings.of(context).languageCode, 'title'),
          onPressed: store.preferences.hideHomeDetails
              ? null : () => _annaEditPhotoDescription(
                  context, store, date, block),
          icon: const Icon(Icons.accessibility_new_outlined),
        ),
        IconButton(
          tooltip: AnnaStrings.of(context).d3('openDay'),
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => PlannerScreen(
                store: store,
                initialDate: date,
              ),
            ),
          ),
          icon: const Icon(Icons.calendar_today_outlined),
        ),
      ],
      actions: [
        OutlinedButton.icon(
          style: actionStyle,
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => MonthScreen(
                store: store,
                initialMonth: DateTime(date.year, date.month),
              ),
            ),
          ),
          icon: const Icon(Icons.calendar_month_outlined),
          label: Text(AnnaStrings.of(context).navMonth),
        ),
        OutlinedButton.icon(
          style: actionStyle,
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => YearScreen(
                store: store,
                initialYear: date.year,
              ),
            ),
          ),
          icon: const Icon(Icons.insights_outlined),
          label: Text(AnnaStrings.of(context).d3('year')),
        ),
      ],
    );
  }
}

class DiarySketchbookScreen extends StatefulWidget {
  final List<DiarySketchPage> initialPages;
  final bool visionBoardMode;
  final Future<bool> Function(List<DiarySketchPage> pages)? onSavePages;
  final VoidCallback? onDraftMediaReleased;

  const DiarySketchbookScreen({
    super.key,
    required this.initialPages,
    this.visionBoardMode = false,
    this.onSavePages,
    this.onDraftMediaReleased,
  });

  @override
  State<DiarySketchbookScreen> createState() =>
      _DiarySketchbookScreenState();
}

class _DiarySketchbookScreenState extends State<DiarySketchbookScreen> {
  late List<DiarySketchPage> pages;
  int pageIndex = 0;
  DiarySketchTool tool = DiarySketchTool.pen;
  int colorValue = 0xFF222222;
  double width = 3;
  double textSize = 22;
  DiarySketchStroke? activeStroke;
  final List<DiarySketchPoint> _activeStrokePoints = <DiarySketchPoint>[];
  final List<DiarySketchPoint> lassoPoints = <DiarySketchPoint>[];
  int _gestureRevision = 0;

  List<DiarySketchStroke>? _selectionWorkingStrokes;
  List<DiarySketchTextElement>? _selectionWorkingText;
  List<DiarySketchImageElement>? _selectionWorkingImages;
  Set<int> _selectionTextIndices = <int>{};
  Set<int> _selectionImageIndices = <int>{};

  final Set<int> selectedStrokeIndices = {};
  final Set<String> selectedTextIds = {};
  final Set<String> selectedImageIds = {};

  final Map<String, List<DiarySketchPage>> _undo = {};
  final Map<String, List<DiarySketchPage>> _redo = {};
  // Full-board snapshots are scoped to Vision Board mode. Legacy Sketchbook
  // retains its lightweight page-scoped history and prior behavior.
  final List<VisionBoardHistoryEntry> _visionUndo = [];
  final List<VisionBoardHistoryEntry> _visionRedo = [];
  final Map<String, int> _retainedDraftMedia = <String, int>{};
  bool _selectionDidMove = false;
  bool _resizeActive = false;
  bool _savingSketch = false;
  bool _discardDialogOpen = false;
  late String _initialPagesSignature;
  final TransformationController _transform = TransformationController();
  final GlobalKey _pageBoundaryKey = GlobalKey();
  late double _visionHalfExtent;
  Size _visionViewport = Size.zero;
  bool _visionCameraCentered = false;

  bool _selectionMoveStarted = false;

  static const _colors = <int>[
    0xFF222222,
    0xFF5B5B66,
    0xFF7A4E3A,
    0xFFC9414A,
    0xFFE76F51,
    0xFFE86D91,
    0xFFD64AA8,
    0xFF9C5BD6,
    0xFF7868D8,
    0xFF4F63C9,
    0xFF4F8EC9,
    0xFF45A6C8,
    0xFF3E9E91,
    0xFF579D78,
    0xFF95A94A,
    0xFFE19A43,
  ];


  @override
  void initState() {
    super.initState();
    pages = widget.initialPages.map(_clonePage).toList();
    if (pages.isEmpty) {
      pages = [DiarySketchPage(id: const Uuid().v4())];
    }
    if (widget.visionBoardMode) tool = DiarySketchTool.hand;
    _visionHalfExtent = VisionBoardWorld.requiredHalfExtent(pages);
    _initialPagesSignature = _pagesSignature(pages);
  }

  String _pagesSignature(List<DiarySketchPage> value) =>
      jsonEncode(value.map((item) => item.toLocalJson()).toList());

  bool get _hasUnsavedChanges =>
      _pagesSignature(pages) != _initialPagesSignature;

  VisionBoardHistoryEntry _boardSnapshot() => VisionBoardHistoryEntry(
        pages.map(_clonePage).toList(growable: false),
        pageIndex,
      );

  void _restoreBoardSnapshot(VisionBoardHistoryEntry entry) {
    setState(() {
      pages = entry.pages.map(_clonePage).toList();
      pageIndex = entry.pageIndex.clamp(0, pages.length - 1);
      _clearSelection();
      _clearSelectionMoveBuffers();
      _selectionMoveStarted = false;
      _selectionDidMove = false;
      activeStroke = null;
      _activeStrokePoints.clear();
      lassoPoints.clear();
      _gestureRevision++;
      if (!widget.visionBoardMode) {
        _transform.value = Matrix4.identity();
      }
    });
    _growVisionToContent();
  }

  void _centerVisionViewport() {
    if (!widget.visionBoardMode || _visionViewport.isEmpty) return;
    _transform.value = VisionBoardWorld.centeredCamera(
      _visionViewport, _visionHalfExtent,
    );
  }

  void _scheduleVisionCenter(Size size) {
    _visionViewport = size;
    if (_visionCameraCentered || size.isEmpty) return;
    _visionCameraCentered = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _centerVisionViewport();
    });
  }

  void _expandVisionWorld(double halfExtent) {
    if (!widget.visionBoardMode || halfExtent <= _visionHalfExtent) return;
    final delta = halfExtent - _visionHalfExtent;
    setState(() => _visionHalfExtent = halfExtent);
    if (!_visionCameraCentered) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _transform.value = VisionBoardWorld.cameraAfterGrowth(
        _transform.value, delta,
      );
    });
  }

  void _growVisionToContent() {
    if (!widget.visionBoardMode) return;
    _expandVisionWorld(VisionBoardWorld.requiredHalfExtent(pages));
  }

  void _growVisionForViewport() {
    if (!widget.visionBoardMode || _visionViewport.isEmpty ||
        !_visionCameraCentered) {
      return;
    }
    _expandVisionWorld(VisionBoardWorld.viewportHalfExtent(
      _transform, _visionViewport, _visionHalfExtent,
    ));
  }

  DiarySketchPoint _visionInsertPoint() =>
      VisionBoardWorld.insertAtCenter(
        _transform, _visionViewport, _visionHalfExtent,
      );

  Future<void> _saveSketch() async {
    if (_savingSketch || !mounted) return;
    final callback = widget.onSavePages;
    if (callback == null) {
      Navigator.pop(context, pages.map(_clonePage).toList(growable: false));
      return;
    }
    setState(() => _savingSketch = true);
    var ok = false;
    try {
      ok = await AgendaStore.commitDiaryDraft(() async {
          if (!mounted) return false;
          return callback(pages.map(_clonePage).toList(growable: false));
        });
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    if (ok) {
      Navigator.pop(context, pages.map(_clonePage).toList(growable: false));
      return;
    }
    setState(() => _savingSketch = false);
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(VisionBoardUiCopy.saveError(AnnaStrings.of(context))),
    ));
  }

  Future<void> _requestDiscard() async {
    if (_discardDialogOpen || _savingSketch || !mounted) return;
    if (!_hasUnsavedChanges) {
      Navigator.pop(context);
      return;
    }
    _discardDialogOpen = true;
    final strings = AnnaStrings.of(context);
    final discard = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(VisionBoardUiCopy.discardTitle(strings)),
        content: Text(VisionBoardUiCopy.discardDetail(strings)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(VisionBoardUiCopy.keep(strings)),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(VisionBoardUiCopy.discard(strings)),
          ),
        ],
      ),
    );
    _discardDialogOpen = false;
    if (!mounted || discard != true) return;
    Navigator.pop(context); // explicit discard; no journal write
  }

  void _applyCollage(VisionBoardCollageStyle style) {
    if (!widget.visionBoardMode || page.imageElements.isEmpty) return;
    final arranged = VisionBoardCollage.arrange(page, style);
    if (_pagesSignature([page]) == _pagesSignature([arranged])) return;
    _replacePage(arranged, history: true);
    _clearSelection();
  }

  void _beginResizeHistory() {
    if (_resizeActive) return;
    _pushHistory();
    _resizeActive = true;
  }

  @override
  void dispose() {
    // Release *only* this editor's in-flight image leases. References
    // committed to journals/Trash remain protected by canonical media GC.
    final hadDraftImports = _retainedDraftMedia.isNotEmpty;
    for (final entry in _retainedDraftMedia.entries) {
      for (var i = 0; i < entry.value; i++) {
        MediaAssetStore.instance.releaseDraftMedia(entry.key);
      }
    }
    _retainedDraftMedia.clear();
    if (hadDraftImports) widget.onDraftMediaReleased?.call();
    _transform.dispose();
    super.dispose();
  }

  DiarySketchPage _clonePage(DiarySketchPage source, {String? id}) =>
      DiarySketchPage(
        id: id ?? source.id,
        paper: source.paper,
        strokes: source.strokes
            .map(
              (stroke) => DiarySketchStroke(
                tool: stroke.tool,
                colorValue: stroke.colorValue,
                width: stroke.width,
                points: stroke.points
                    .map((point) => DiarySketchPoint(point.x, point.y))
                    .toList(),
              ),
            )
            .toList(),
        textElements: source.textElements
            .map(
              (element) => DiarySketchTextElement(
                id: element.id,
                text: element.text,
                x: element.x,
                y: element.y,
                fontSize: element.fontSize,
                colorValue: element.colorValue,
              ),
            )
            .toList(),
        imageElements: source.imageElements
            .map(
              (element) => DiarySketchImageElement(
                id: element.id,
                imageBase64: element.imageBase64,
                mediaAssetId: element.mediaAssetId,
                x: element.x,
                y: element.y,
                width: element.width,
                height: element.height,
              ),
            )
            .toList(),
      );

  DiarySketchPage get page => pages[pageIndex];

  void _clearSelection() {
    selectedStrokeIndices.clear();
    selectedTextIds.clear();
    selectedImageIds.clear();
  }

  DiarySketchPage _historySnapshot(DiarySketchPage source) =>
      DiarySketchPage(
        id: source.id,
        paper: source.paper,
        strokes: List<DiarySketchStroke>.unmodifiable(source.strokes),
        textElements:
            List<DiarySketchTextElement>.unmodifiable(source.textElements),
        imageElements:
            List<DiarySketchImageElement>.unmodifiable(source.imageElements),
      );

  int _historyLimit(DiarySketchPage source) {
    var pointCount = 0;
    for (final stroke in source.strokes) {
      pointCount += stroke.points.length;
    }
    if (pointCount > 5000) return 12;
    if (pointCount > 1500) return 20;
    return 32;
  }

  void _pushHistory() {
    if (widget.visionBoardMode) {
      _visionUndo.add(_boardSnapshot());
      if (_visionUndo.length > 24) _visionUndo.removeAt(0);
      _visionRedo.clear();
      return;
    }
    final stack = _undo.putIfAbsent(page.id, () => []);
    stack.add(_historySnapshot(page));
    final limit = _historyLimit(page);
    if (stack.length > limit) {
      stack.removeRange(0, stack.length - limit);
    }
    _redo[page.id] = [];
  }

  void _replacePage(
    DiarySketchPage value, {
    bool history = false,
  }) {
    if (history) _pushHistory();
    setState(() => pages[pageIndex] = value);
    _growVisionToContent();
  }

  void _undoAction() {
    if (widget.visionBoardMode) {
      if (_visionUndo.isEmpty) return;
      final previous = _visionUndo.removeLast();
      _visionRedo.add(_boardSnapshot());
      if (_visionRedo.length > 24) _visionRedo.removeAt(0);
      _restoreBoardSnapshot(previous);
      return;
    }
    final stack = _undo[page.id];
    if (stack == null || stack.isEmpty) return;
    final previous = stack.removeLast();
    _redo.putIfAbsent(page.id, () => []).add(_historySnapshot(page));
    setState(() {
      pages[pageIndex] = previous;
      _clearSelection();
      activeStroke = null;
      _activeStrokePoints.clear();
      lassoPoints.clear();
      _gestureRevision++;
    });
  }

  void _redoAction() {
    if (widget.visionBoardMode) {
      if (_visionRedo.isEmpty) return;
      final next = _visionRedo.removeLast();
      _visionUndo.add(_boardSnapshot());
      if (_visionUndo.length > 24) _visionUndo.removeAt(0);
      _restoreBoardSnapshot(next);
      return;
    }
    final stack = _redo[page.id];
    if (stack == null || stack.isEmpty) return;
    final next = stack.removeLast();
    _undo.putIfAbsent(page.id, () => []).add(_historySnapshot(page));
    setState(() {
      pages[pageIndex] = next;
      _clearSelection();
      activeStroke = null;
      _activeStrokePoints.clear();
      lassoPoints.clear();
      _gestureRevision++;
    });
  }

  DiarySketchPoint _point(Offset local, Size size) {
    if (widget.visionBoardMode) {
      return VisionBoardWorld.fromScene(local, _visionHalfExtent);
    }
    final canvasWidth = size.width <= 0 ? 1.0 : size.width;
    final canvasHeight = size.height <= 0 ? 1.0 : size.height;
    return DiarySketchPoint(
      (local.dx / canvasWidth).clamp(0.0, 1.0),
      (local.dy / canvasHeight).clamp(0.0, 1.0),
    );
  }

  DiarySketchPoint _strokeCenter(DiarySketchStroke stroke) {
    if (stroke.points.isEmpty) return const DiarySketchPoint(0, 0);
    var sx = 0.0;
    var sy = 0.0;
    for (final point in stroke.points) {
      sx += point.x;
      sy += point.y;
    }
    return DiarySketchPoint(
      sx / stroke.points.length,
      sy / stroke.points.length,
    );
  }

  double _distanceSquared(DiarySketchPoint a, DiarySketchPoint b) {
    final dx = a.x - b.x;
    final dy = a.y - b.y;
    return dx * dx + dy * dy;
  }

  bool _appendSampledPoint(
    List<DiarySketchPoint> buffer,
    DiarySketchPoint point,
    Size size, {
    double minPixels = 1.8,
  }) {
    if (buffer.isEmpty) {
      buffer.add(point);
      return true;
    }
    final last = buffer.last;
    final sampleWidth = widget.visionBoardMode
        ? VisionBoardWorld.unit : (size.width <= 0 ? 1 : size.width);
    final sampleHeight = widget.visionBoardMode
        ? VisionBoardWorld.unitY : (size.height <= 0 ? 1 : size.height);
    final dx = (point.x - last.x) * sampleWidth;
    final dy = (point.y - last.y) * sampleHeight;
    if (dx * dx + dy * dy < minPixels * minPixels) return false;
    buffer.add(point);
    return true;
  }

  void _resetGesturePreview() {
    activeStroke = null;
    _activeStrokePoints.clear();
    lassoPoints.clear();
    _gestureRevision++;
  }

  void _prepareSelectionMove() {
    _selectionWorkingStrokes = List<DiarySketchStroke>.of(page.strokes);
    _selectionWorkingText =
        List<DiarySketchTextElement>.of(page.textElements);
    _selectionWorkingImages =
        List<DiarySketchImageElement>.of(page.imageElements);

    _selectionTextIndices = {
      for (var i = 0; i < page.textElements.length; i++)
        if (selectedTextIds.contains(page.textElements[i].id)) i,
    };
    _selectionImageIndices = {
      for (var i = 0; i < page.imageElements.length; i++)
        if (selectedImageIds.contains(page.imageElements[i].id)) i,
    };
  }

  void _clearSelectionMoveBuffers() {
    _selectionWorkingStrokes = null;
    _selectionWorkingText = null;
    _selectionWorkingImages = null;
    _selectionTextIndices = <int>{};
    _selectionImageIndices = <int>{};
  }

  bool _insidePolygon(
    DiarySketchPoint point,
    List<DiarySketchPoint> polygon,
  ) {
    if (polygon.length < 3) return false;
    var inside = false;
    for (var i = 0, j = polygon.length - 1;
        i < polygon.length;
        j = i++) {
      final pi = polygon[i];
      final pj = polygon[j];
      final denominator =
          (pj.y - pi.y).abs() < 0.000001 ? 0.000001 : pj.y - pi.y;
      final intersects = ((pi.y > point.y) != (pj.y > point.y)) &&
          (point.x <
              (pj.x - pi.x) * (point.y - pi.y) / denominator + pi.x);
      if (intersects) inside = !inside;
    }
    return inside;
  }

  void _selectAt(DiarySketchPoint point) {
    _clearSelection();

    for (final image in page.imageElements.reversed) {
      if (point.x >= image.x &&
          point.x <= image.x + image.width &&
          point.y >= image.y &&
          point.y <= image.y + image.height) {
        selectedImageIds.add(image.id);
        return;
      }
    }

    for (final element in page.textElements.reversed) {
      final estimatedWidth =
          (element.text.length * element.fontSize * 0.00095).clamp(0.12, 0.7);
      final estimatedHeight =
          (element.fontSize * 0.0028).clamp(0.05, 0.18);
      if (point.x >= element.x &&
          point.x <= element.x + estimatedWidth &&
          point.y >= element.y &&
          point.y <= element.y + estimatedHeight) {
        selectedTextIds.add(element.id);
        return;
      }
    }

    var bestIndex = -1;
    var bestDistance = double.infinity;
    for (var index = 0; index < page.strokes.length; index++) {
      final stroke = page.strokes[index];
      if (stroke.points.isEmpty) continue;
      var distance = _distanceSquared(point, _strokeCenter(stroke));
      for (final strokePoint in stroke.points) {
        final candidate = _distanceSquared(point, strokePoint);
        if (candidate < distance) distance = candidate;
      }
      if (distance < bestDistance) {
        bestDistance = distance;
        bestIndex = index;
      }
    }
    if (bestIndex >= 0 && bestDistance <= 0.012) {
      selectedStrokeIndices.add(bestIndex);
    }
  }

  void _start(DragStartDetails details, Size size) {
    if (tool == DiarySketchTool.hand) return;
    final p = _point(details.localPosition, size);

    if (tool == DiarySketchTool.select) {
      setState(() {
        _selectAt(p);
        _selectionMoveStarted =
            selectedStrokeIndices.isNotEmpty ||
                selectedTextIds.isNotEmpty ||
                selectedImageIds.isNotEmpty;
        _selectionDidMove = false;
        if (_selectionMoveStarted) {
          _prepareSelectionMove();
        }
      });
      return;
    }

    if (tool == DiarySketchTool.lasso) {
      setState(() {
        activeStroke = null;
        _activeStrokePoints.clear();
        lassoPoints
          ..clear()
          ..add(p);
        _gestureRevision++;
      });
      return;
    }

    setState(() {
      lassoPoints.clear();
      _activeStrokePoints
        ..clear()
        ..add(p);
      activeStroke = DiarySketchStroke(
        tool: tool,
        colorValue: colorValue,
        width: width,
        points: _activeStrokePoints,
      );
      _gestureRevision++;
    });
  }

  void _moveSelection(Offset delta, Size size) {
    final basisWidth = widget.visionBoardMode
        ? VisionBoardWorld.unit : (size.width <= 0 ? 1 : size.width);
    final basisHeight = widget.visionBoardMode
        ? VisionBoardWorld.unitY : (size.height <= 0 ? 1 : size.height);
    final dx = delta.dx / basisWidth;
    final dy = delta.dy / basisHeight;
    if (dx == 0 && dy == 0) return;

    final strokes = _selectionWorkingStrokes;
    final texts = _selectionWorkingText;
    final images = _selectionWorkingImages;
    if (strokes == null || texts == null || images == null) return;
    if (!_selectionDidMove) {
      _pushHistory(); // one undo entry per drag, not per touch or pixel
      _selectionDidMove = true;
    }

    for (final index in selectedStrokeIndices) {
      if (index < 0 || index >= strokes.length) continue;
      final stroke = strokes[index];
      strokes[index] = stroke.copyWith(
        points: stroke.points
            .map(
              (point) => DiarySketchPoint(
                widget.visionBoardMode
                    ? point.x + dx : (point.x + dx).clamp(0.0, 1.0),
                widget.visionBoardMode
                    ? point.y + dy : (point.y + dy).clamp(0.0, 1.0),
              ),
            )
            .toList(growable: false),
      );
    }

    for (final index in _selectionTextIndices) {
      if (index < 0 || index >= texts.length) continue;
      final element = texts[index];
      texts[index] = element.copyWith(
        x: widget.visionBoardMode
            ? element.x + dx : (element.x + dx).clamp(0.0, 0.96),
        y: widget.visionBoardMode
            ? element.y + dy : (element.y + dy).clamp(0.0, 0.96),
      );
    }

    for (final index in _selectionImageIndices) {
      if (index < 0 || index >= images.length) continue;
      final element = images[index];
      images[index] = element.copyWith(
        x: widget.visionBoardMode
            ? element.x + dx
            : (element.x + dx).clamp(
                0.0, (1.0 - element.width).clamp(0.0, 1.0)),
        y: widget.visionBoardMode
            ? element.y + dy
            : (element.y + dy).clamp(
                0.0, (1.0 - element.height).clamp(0.0, 1.0)),
      );
    }

    setState(() {
      pages[pageIndex] = DiarySketchPage(
        id: page.id,
        paper: page.paper,
        strokes: strokes,
        textElements: texts,
        imageElements: images,
      );
    });
    _growVisionToContent();
  }

  void _update(DragUpdateDetails details, Size size) {
    if (tool == DiarySketchTool.hand) return;

    if (tool == DiarySketchTool.select) {
      if (_selectionMoveStarted) {
        _moveSelection(details.delta, size);
      }
      return;
    }

    final p = _point(details.localPosition, size);
    if (tool == DiarySketchTool.lasso) {
      if (!_appendSampledPoint(
        lassoPoints,
        p,
        size,
        minPixels: 3,
      )) {
        return;
      }
      setState(() => _gestureRevision++);
      return;
    }

    final current = activeStroke;
    if (current == null) return;

    if (current.tool == DiarySketchTool.line ||
        current.tool == DiarySketchTool.rectangle ||
        current.tool == DiarySketchTool.ellipse ||
        current.tool == DiarySketchTool.arrow) {
      if (_activeStrokePoints.length == 1) {
        _activeStrokePoints.add(p);
      } else {
        _activeStrokePoints[1] = p;
      }
      setState(() => _gestureRevision++);
      return;
    }

    final minPixels = current.tool == DiarySketchTool.highlighter ||
            current.tool == DiarySketchTool.eraser
        ? 2.4
        : 1.8;
    if (!_appendSampledPoint(
      _activeStrokePoints,
      p,
      size,
      minPixels: minPixels,
    )) {
      return;
    }
    setState(() => _gestureRevision++);
  }

  void _finishLasso() {
    final polygon = List<DiarySketchPoint>.of(lassoPoints);
    if (polygon.length < 3) {
      setState(() {
        lassoPoints.clear();
        _gestureRevision++;
        tool = DiarySketchTool.select;
      });
      return;
    }

    _clearSelection();
    for (var index = 0; index < page.strokes.length; index++) {
      if (_insidePolygon(_strokeCenter(page.strokes[index]), polygon)) {
        selectedStrokeIndices.add(index);
      }
    }
    for (final element in page.textElements) {
      if (_insidePolygon(
        DiarySketchPoint(element.x, element.y),
        polygon,
      )) {
        selectedTextIds.add(element.id);
      }
    }
    for (final element in page.imageElements) {
      if (_insidePolygon(
        DiarySketchPoint(
          element.x + element.width / 2,
          element.y + element.height / 2,
        ),
        polygon,
      )) {
        selectedImageIds.add(element.id);
      }
    }

    setState(() {
      lassoPoints.clear();
      _gestureRevision++;
      tool = DiarySketchTool.select;
    });
  }

  void _end(DragEndDetails details) {
    if (tool == DiarySketchTool.hand) return;

    if (tool == DiarySketchTool.select) {
      _selectionMoveStarted = false;
      _selectionDidMove = false;
      _clearSelectionMoveBuffers();
      return;
    }

    if (tool == DiarySketchTool.lasso) {
      _finishLasso();
      return;
    }

    final stroke = activeStroke;
    if (stroke == null || _activeStrokePoints.isEmpty) return;

    final frozenStroke = DiarySketchStroke(
      tool: stroke.tool,
      colorValue: stroke.colorValue,
      width: stroke.width,
      points: List<DiarySketchPoint>.unmodifiable(
        _activeStrokePoints.map(
          (point) => DiarySketchPoint(point.x, point.y),
        ),
      ),
    );

    _pushHistory();
    setState(() {
      pages[pageIndex] = page.copyWith(
        strokes: [...page.strokes, frozenStroke],
      );
      _resetGesturePreview();
    });
    _growVisionToContent();
  }

  Future<void> _addText() async {
    if (_savingSketch) return;
    DiarySketchTextElement? existing;
    if (selectedTextIds.length == 1) {
      final id = selectedTextIds.first;
      for (final item in page.textElements) {
        if (item.id == id) {
          existing = item;
          break;
        }
      }
    }

    // TextFormField owns its controller throughout the dialog exit animation.
    // Disposing a manual controller as soon as showDialog resolves leaves
    // TextField still mounted and crashes Flutter during the pop transition.
    var draftText = existing?.text ?? '';
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(existing == null ? AnnaStrings.of(context).d3('addText') : AnnaStrings.of(context).d3('editText')),
        content: TextFormField(
          initialValue: draftText,
          onChanged: (value) => draftText = value,
          autofocus: true,
          minLines: 2,
          maxLines: 6,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            hintText: AnnaStrings.of(context).d3('writePage'),
            border: const OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(AnnaStrings.of(context).cancel),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, draftText.trim()),
            child: Text(AnnaStrings.of(context).d3('insert')),
          ),
        ],
      ),
    );
    if (value == null || value.isEmpty || !mounted || _savingSketch) return;

    _pushHistory();
    if (existing == null) {
      final anchor = widget.visionBoardMode
          ? _visionInsertPoint()
          : const DiarySketchPoint(.12, .12);
      final element = DiarySketchTextElement(
        id: const Uuid().v4(),
        text: value,
        x: anchor.x,
        y: anchor.y,
        fontSize: textSize,
        colorValue: colorValue,
      );
      setState(() {
        pages[pageIndex] = page.copyWith(
          textElements: [...page.textElements, element],
        );
        _clearSelection();
        selectedTextIds.add(element.id);
        tool = DiarySketchTool.select;
      });
      _growVisionToContent();
    } else {
      final existingId = existing.id;
      final updated = page.textElements
          .map(
            (item) => item.id == existingId
                ? item.copyWith(
                    text: value,
                    fontSize: textSize,
                    colorValue: colorValue,
                  )
                : item,
          )
          .toList();
      setState(() {
        pages[pageIndex] = page.copyWith(textElements: updated);
        tool = DiarySketchTool.select;
      });
    }
  }

  Future<void> _addImage() async {
    if (_savingSketch) return;
    final source = await _chooseDiaryImageSource(context);
    if (source == null || !mounted || _savingSketch) return;

    try {
      final imageBytes = await _pickCompressedDiaryImageBytes(
        source,
        maxSide: 1280,
        quality: 80,
        fallbackMaxSide: 1100,
        fallbackQuality: 74,
      );
      if (imageBytes == null || !mounted || _savingSketch) return;
      final mediaAssetId =
          await MediaAssetStore.instance.putForDraft(imageBytes);
      if (!mounted || _savingSketch) {
        MediaAssetStore.instance.releaseDraftMedia(mediaAssetId);
        widget.onDraftMediaReleased?.call();
        return;
      }
      _retainedDraftMedia.update(
        mediaAssetId, (count) => count + 1, ifAbsent: () => 1,
      );
      _pushHistory();
      final anchor = widget.visionBoardMode
          ? _visionInsertPoint()
          : const DiarySketchPoint(.38, .29);
      final element = DiarySketchImageElement(
        id: const Uuid().v4(),
        mediaAssetId: mediaAssetId,
        x: anchor.x - .26,
        y: anchor.y - .17,
      );
      setState(() {
        final updated = page.copyWith(
          imageElements: [...page.imageElements, element],
        );
        // Freeform boards never auto-snap newly imported photos back into
        // the original three/four preset frames. Collage is opt-in only.
        pages[pageIndex] = updated;
        _clearSelection();
        selectedImageIds.add(element.id);
        tool = DiarySketchTool.select;
      });
      _growVisionToContent();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AnnaStrings.of(context).d3('imageNotInserted'))),
      );
    }
  }

  void _deleteSelection() {
    if (selectedStrokeIndices.isEmpty &&
        selectedTextIds.isEmpty &&
        selectedImageIds.isEmpty) {
      return;
    }
    _pushHistory();

    final strokes = <DiarySketchStroke>[];
    for (var index = 0; index < page.strokes.length; index++) {
      if (!selectedStrokeIndices.contains(index)) {
        strokes.add(page.strokes[index]);
      }
    }

    _replacePage(
      page.copyWith(
        strokes: strokes,
        textElements: page.textElements
            .where((item) => !selectedTextIds.contains(item.id))
            .toList(),
        imageElements: page.imageElements
            .where((item) => !selectedImageIds.contains(item.id))
            .toList(),
      ),
    );
    setState(_clearSelection);
  }

  void _resizeSelectedImage(double value) {
    if (selectedImageIds.length != 1) return;
    _beginResizeHistory();
    final id = selectedImageIds.first;
    final images = page.imageElements.map((item) {
      if (item.id != id) return item;
      final ratio = item.height / (item.width <= 0 ? 1 : item.width);
      final nextHeight = (value * ratio).clamp(0.08, 0.9);
      return item.copyWith(
        width: value,
        height: nextHeight,
        x: widget.visionBoardMode
            ? item.x : item.x.clamp(0.0, (1.0 - value).clamp(0.0, 1.0)),
        y: widget.visionBoardMode
            ? item.y : item.y.clamp(
                0.0, (1.0 - nextHeight).clamp(0.0, 1.0)),
      );
    }).toList();
    setState(() => pages[pageIndex] = page.copyWith(imageElements: images));
    _growVisionToContent();
  }

  void _resizeSelectedText(double value) {
    if (selectedTextIds.length != 1) return;
    _beginResizeHistory();
    final id = selectedTextIds.first;
    final texts = page.textElements
        .map(
          (item) => item.id == id ? item.copyWith(fontSize: value) : item,
        )
        .toList();
    setState(() {
      textSize = value;
      pages[pageIndex] = page.copyWith(textElements: texts);
    });
  }

  void _addPage() {
    if (pages.length >= 64) return;
    if (widget.visionBoardMode) _pushHistory();
    setState(() {
      pages.add(
        DiarySketchPage(
          id: const Uuid().v4(),
          paper: page.paper,
        ),
      );
      pageIndex = pages.length - 1;
      _clearSelection();
      activeStroke = null;
      _activeStrokePoints.clear();
      lassoPoints.clear();
      _gestureRevision++;
      _transform.value = Matrix4.identity();
    });
  }

  void _duplicatePage() {
    if (pages.length >= 64) return;
    if (widget.visionBoardMode) _pushHistory();
    final duplicated = DiarySketchPage(
      id: const Uuid().v4(),
      paper: page.paper,
      strokes: page.strokes
          .map(
            (stroke) => DiarySketchStroke(
              tool: stroke.tool,
              colorValue: stroke.colorValue,
              width: stroke.width,
              points: stroke.points
                  .map((point) => DiarySketchPoint(point.x, point.y))
                  .toList(),
            ),
          )
          .toList(),
      textElements: page.textElements
          .map(
            (element) => DiarySketchTextElement(
              id: const Uuid().v4(),
              text: element.text,
              x: element.x,
              y: element.y,
              fontSize: element.fontSize,
              colorValue: element.colorValue,
            ),
          )
          .toList(),
      imageElements: page.imageElements
          .map(
            (element) => DiarySketchImageElement(
              id: const Uuid().v4(),
              imageBase64: element.imageBase64,
              mediaAssetId: element.mediaAssetId,
              x: element.x,
              y: element.y,
              width: element.width,
              height: element.height,
            ),
          )
          .toList(),
    );
    setState(() {
      pages.insert(pageIndex + 1, duplicated);
      pageIndex++;
      _clearSelection();
      _transform.value = Matrix4.identity();
    });
  }

  void _deletePage() {
    if (widget.visionBoardMode) _pushHistory();
    if (pages.length <= 1) {
      if (!widget.visionBoardMode) _pushHistory();
      setState(() {
        pages[pageIndex] = DiarySketchPage(
          id: page.id,
          paper: page.paper,
        );
        _clearSelection();
      });
      return;
    }
    setState(() {
      pages.removeAt(pageIndex);
      pageIndex = pageIndex.clamp(0, pages.length - 1);
      _clearSelection();
      activeStroke = null;
      _activeStrokePoints.clear();
      lassoPoints.clear();
      _gestureRevision++;
      _transform.value = Matrix4.identity();
    });
  }

  Future<void> _exportPng() async {
    final strings = AnnaStrings.of(context);
    final exportTitle = strings.d3('exportSketch');
    final exportedMessage = strings.d3('sketchExported');
    final exportFailedMessage = strings.d3('sketchExportFailed');
    final selectedStrokes = {...selectedStrokeIndices};
    final selectedTexts = {...selectedTextIds};
    final selectedImages = {...selectedImageIds};

    setState(_clearSelection);
    await WidgetsBinding.instance.endOfFrame;

    try {
      final boundary = _pageBoundaryKey.currentContext?.findRenderObject()
          as RenderRepaintBoundary?;
      if (boundary == null) return;

      final image = await boundary.toImage(pixelRatio: 2.5);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return;
      final bytes = data.buffer.asUint8List();

      final path = await FilePicker.saveFile(
        dialogTitle: exportTitle,
        fileName:
            'annas-diary-sketch-${DateFormat('yyyyMMdd-HHmm').format(DateTime.now())}.png',
        type: FileType.custom,
        allowedExtensions: const ['png'],
        bytes: bytes,
      );

      if (!mounted) return;
      if (path != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(exportedMessage)),
        );
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(exportFailedMessage),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          selectedStrokeIndices
            ..clear()
            ..addAll(selectedStrokes);
          selectedTextIds
            ..clear()
            ..addAll(selectedTexts);
          selectedImageIds
            ..clear()
            ..addAll(selectedImages);
        });
      }
    }
  }

  IconData _toolIcon(DiarySketchTool value) => switch (value) {
        DiarySketchTool.pen => Icons.edit_outlined,
        DiarySketchTool.highlighter => Icons.border_color_outlined,
        DiarySketchTool.eraser => Icons.auto_fix_normal_outlined,
        DiarySketchTool.line => Icons.horizontal_rule,
        DiarySketchTool.rectangle => Icons.crop_square,
        DiarySketchTool.ellipse => Icons.circle_outlined,
        DiarySketchTool.arrow => Icons.arrow_forward_outlined,
        DiarySketchTool.select => Icons.open_with_outlined,
        DiarySketchTool.lasso => Icons.gesture_outlined,
        DiarySketchTool.hand => Icons.pan_tool_alt_outlined,
      };

  String _toolLabel(DiarySketchTool value, AnnaStrings strings) => switch (value) {
        DiarySketchTool.pen => strings.d3('pen'),
        DiarySketchTool.highlighter => strings.d3('highlighter'),
        DiarySketchTool.eraser => strings.d3('eraser'),
        DiarySketchTool.line => strings.d3('line'),
        DiarySketchTool.rectangle => strings.d3('rectangle'),
        DiarySketchTool.ellipse => strings.d3('ellipse'),
        DiarySketchTool.arrow => VisionBoardUiCopy.arrow(strings),
        DiarySketchTool.select => strings.d3('select'),
        DiarySketchTool.lasso => strings.d3('lasso'),
        DiarySketchTool.hand => strings.d3('zoom'),
      };

  String _paperLabel(DiarySketchPaper value, AnnaStrings strings) => switch (value) {
        DiarySketchPaper.plain => strings.d3('plainPaper'),
        DiarySketchPaper.ruled => strings.d3('ruledPaper'),
        DiarySketchPaper.grid => strings.d3('gridPaper'),
        DiarySketchPaper.dots => strings.d3('dotsPaper'),
      };

  Widget _canvas(Size size) {
    final currentPage = page;
    final worldOrigin = widget.visionBoardMode
        ? Offset(VisionBoardWorld.origin(_visionHalfExtent),
            VisionBoardWorld.originY(_visionHalfExtent))
        : Offset.zero;
    final unitX = widget.visionBoardMode ? VisionBoardWorld.unit : size.width;
    final unitY = widget.visionBoardMode ? VisionBoardWorld.unitY : size.height;
    final scene = Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(
            painter: DiarySketchPainter(
              page: currentPage,
              activeStroke: activeStroke,
              selectedStrokeIndices: Set<int>.of(selectedStrokeIndices),
              lassoPoints: lassoPoints,
              gestureRevision: _gestureRevision,
              worldOrigin: widget.visionBoardMode ? worldOrigin : null,
              worldUnitY: VisionBoardWorld.unitY,
            ),
            child: const SizedBox.expand(),
          ),
          ...currentPage.imageElements.map(
            (element) {
              final selected = selectedImageIds.contains(element.id);
              return Positioned(
                left: worldOrigin.dx + element.x * unitX,
                top: worldOrigin.dy + element.y * unitY,
                width: element.width * unitX,
                height: element.height * unitY,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: selected
                        ? Border.all(
                            color: Theme.of(context).colorScheme.primary,
                            width: 2.5,
                          )
                        : null,
                  ),
                  child: DiaryMediaImage(
                    assetId: element.mediaAssetId,
                    fallbackBase64: element.imageBase64,
                    fit: BoxFit.cover,
                    empty: const ColoredBox(
                      color: Color(0xFFF0F0F0),
                      child: Center(
                        child: Icon(Icons.broken_image_outlined),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
          ...currentPage.textElements.map(
            (element) {
              final selected = selectedTextIds.contains(element.id);
              return Positioned(
                left: worldOrigin.dx + element.x * unitX,
                top: worldOrigin.dy + element.y * unitY,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: selected
                        ? Border.all(
                            color: Theme.of(context).colorScheme.primary,
                            width: 1.5,
                          )
                        : null,
                    color: selected
                        ? Colors.white.withValues(alpha: 0.5)
                        : null,
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Text(
                      element.text,
                      style: TextStyle(
                        color: Color(element.colorValue),
                        fontSize: element.fontSize,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      );
    // The large virtual scene must not be its own raster cache layer:
    // export only the *visible viewport* in Vision Board mode.
    return widget.visionBoardMode
        ? scene
        : RepaintBoundary(key: _pageBoundaryKey, child: scene);
  }

  Widget _selectionControls() {
    DiarySketchImageElement? image;
    if (selectedImageIds.length == 1) {
      final id = selectedImageIds.first;
      for (final item in page.imageElements) {
        if (item.id == id) {
          image = item;
          break;
        }
      }
    }

    DiarySketchTextElement? textElement;
    if (selectedTextIds.length == 1) {
      final id = selectedTextIds.first;
      for (final item in page.textElements) {
        if (item.id == id) {
          textElement = item;
          break;
        }
      }
    }

    if (image == null && textElement == null) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      child: Row(
        children: [
          Icon(
            image != null ? Icons.photo_size_select_large : Icons.text_fields,
            size: 18,
          ),
          const SizedBox(width: 8),
          Text(image != null ? AnnaStrings.of(context).d3('imageSize') : AnnaStrings.of(context).d3('textSize')),
          Expanded(
            child: Slider(
              min: image != null ? 0.15 : 12,
              max: image != null ? 0.9 : 48,
              value: image != null
                  ? image.width.clamp(0.15, 0.9)
                  : textElement!.fontSize.clamp(12, 48),
              onChangeStart: (_) => _beginResizeHistory(),
              onChangeEnd: (_) => _resizeActive = false,
              onChanged:
                  image != null ? _resizeSelectedImage : _resizeSelectedText,
            ),
          ),
        ],
      ),
    );
  }


  void _zoomVision(double multiplier) {
    if (_visionViewport.isEmpty) return;
    final focal = Offset(
      _visionViewport.width / 2, _visionViewport.height / 2);
    final worldPoint = _transform.toScene(focal);
    final scale = (VisionBoardWorld.cameraScale(_transform.value) * multiplier)
        .clamp(VisionBoardWorld.minScale, VisionBoardWorld.maxScale)
        .toDouble();
    _transform.value = Matrix4.identity()
      ..setEntry(0, 0, scale)
      ..setEntry(1, 1, scale)
      ..setTranslationRaw(
        focal.dx - worldPoint.dx * scale,
        focal.dy - worldPoint.dy * scale, 0);
    _growVisionForViewport();
  }

  Future<void> _showVisionInsertMenu() async {
    if (!widget.visionBoardMode || _savingSketch || !mounted) return;
    final strings = AnnaStrings.of(context);
    final action = await showModalBottomSheet<VisionBoardInsertAction>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text(VisionBoardUiCopy.addHere(strings))),
            ListTile(
              leading: const Icon(Icons.add_photo_alternate_outlined),
              title: Text(VisionBoardUiCopy.photo(strings)),
              onTap: () => Navigator.pop(sheet, VisionBoardInsertAction.photo),
            ),
            ListTile(
              leading: const Icon(Icons.text_fields_outlined),
              title: Text(VisionBoardUiCopy.text(strings)),
              onTap: () => Navigator.pop(sheet, VisionBoardInsertAction.text),
            ),
            ListTile(
              leading: const Icon(Icons.arrow_forward_outlined),
              title: Text(VisionBoardUiCopy.arrow(strings)),
              onTap: () => Navigator.pop(sheet, VisionBoardInsertAction.arrow),
            ),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(VisionBoardUiCopy.draw(strings)),
              onTap: () => Navigator.pop(sheet, VisionBoardInsertAction.draw),
            ),
          ],
        ),
      ),
    );
    if (action == null || !mounted || _savingSketch) return;
    switch (action) {
      case VisionBoardInsertAction.photo:
        await _addImage();
      case VisionBoardInsertAction.text:
        await _addText();
      case VisionBoardInsertAction.arrow:
        setState(() => tool = DiarySketchTool.arrow);
      case VisionBoardInsertAction.draw:
        setState(() => tool = DiarySketchTool.pen);
    }
  }

  Widget _visionWorldViewport() => LayoutBuilder(
    builder: (context, constraints) {
      final viewport = Size(constraints.maxWidth, constraints.maxHeight);
      _scheduleVisionCenter(viewport);
      final sceneSide = _visionHalfExtent * 2;
      final sceneSize = Size(sceneSide, sceneSide);
      return Material(
        color: const Color(0xFFFCFBFD),
        clipBehavior: Clip.hardEdge,
        borderRadius: BorderRadius.circular(10),
        child: Stack(
          children: [
            Positioned.fill(
              child: RepaintBoundary(
                key: _pageBoundaryKey,
                child: ClipRect(
                  child: InteractiveViewer(
                    transformationController: _transform,
                    constrained: false,
                    minScale: VisionBoardWorld.minScale,
                    maxScale: VisionBoardWorld.maxScale,
                    panEnabled: tool == DiarySketchTool.hand,
                    scaleEnabled: true,
                    onInteractionUpdate: (_) => _growVisionForViewport(),
                    child: SizedBox(
                      width: sceneSide,
                      height: sceneSide,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: tool == DiarySketchTool.select
                            ? (details) => setState(() => _selectAt(
                                _point(details.localPosition, sceneSize)))
                            : null,
                        onPanStart: tool == DiarySketchTool.hand
                            ? null : (d) => _start(d, sceneSize),
                        onPanUpdate: tool == DiarySketchTool.hand
                            ? null : (d) => _update(d, sceneSize),
                        onPanEnd: tool == DiarySketchTool.hand
                            ? null : _end,
                        child: _canvas(sceneSize),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 8, bottom: 8,
              child: Material(
                color: Theme.of(context).colorScheme.surface.withValues(
                  alpha: .91),
                borderRadius: BorderRadius.circular(24),
                elevation: 2,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: VisionBoardUiCopy.zoomOut(AnnaStrings.of(context)),
                      onPressed: () => _zoomVision(.72),
                      icon: const Icon(Icons.remove),
                    ),
                    IconButton(
                      tooltip: VisionBoardUiCopy.center(AnnaStrings.of(context)),
                      onPressed: _centerVisionViewport,
                      icon: const Icon(Icons.center_focus_strong_outlined),
                    ),
                    IconButton(
                      tooltip: VisionBoardUiCopy.zoomIn(AnnaStrings.of(context)),
                      onPressed: () => _zoomVision(1.4),
                      icon: const Icon(Icons.add),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final undoAvailable = widget.visionBoardMode
        ? _visionUndo.isNotEmpty
        : (_undo[page.id] ?? const []).isNotEmpty;
    final redoAvailable = widget.visionBoardMode
        ? _visionRedo.isNotEmpty
        : (_redo[page.id] ?? const []).isNotEmpty;
    final hasSelection = selectedStrokeIndices.isNotEmpty ||
        selectedTextIds.isNotEmpty ||
        selectedImageIds.isNotEmpty;

    return PopScope<List<DiarySketchPage>>(
      canPop: !widget.visionBoardMode && !_savingSketch,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && widget.visionBoardMode) {
          unawaited(_requestDiscard());
        }
      },
      child: Scaffold(
      appBar: AppBar(
        title: Text(
          widget.visionBoardMode
              ? VisionBoardUiCopy.editor(AnnaStrings.of(context))
              : 'Sketchbook',
          style: const TextStyle(fontWeight: FontWeight.w900),
        ),
        actions: [
          IconButton(
            tooltip: AnnaStrings.of(context).d3('exportPng'),
            onPressed: _savingSketch ? null : _exportPng,
            icon: const Icon(Icons.ios_share_outlined),
          ),
          IconButton(
            tooltip: AnnaStrings.of(context).d3('saveSketch'),
            onPressed: _savingSketch ? null : _saveSketch,
            icon: _savingSketch
                ? const SizedBox(
                    width: 20, height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.check),
          ),
        ],
      ),
      body: AbsorbPointer(
        key: const ValueKey('vision-board-save-freeze'),
        absorbing: _savingSketch,
        child: SafeArea(
        child: Column(
          children: [
            SizedBox(
              height: 58,
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                scrollDirection: Axis.horizontal,
                children: DiarySketchTool.values.map((value) {
                  final selected = tool == value;
                  return Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      selected: selected,
                      avatar: Icon(_toolIcon(value), size: 18),
                      label: Text(_toolLabel(value, AnnaStrings.of(context))),
                      onSelected: (_) => setState(() {
                        tool = value;
                        _resetGesturePreview();
                        _clearSelectionMoveBuffers();
                      }),
                    ),
                  );
                }).toList(),
              ),
            ),
            SizedBox(
              height: 48,
              child: Row(
                children: [
                  // Keep the primary action visible on narrow phones; the
                  // remaining tools can scroll horizontally.
                  IconButton(
                    key: widget.visionBoardMode
                        ? const ValueKey('vision-board-add-content')
                        : const ValueKey('sketchbook-add-page'),
                    tooltip: widget.visionBoardMode
                        ? VisionBoardUiCopy.addHere(AnnaStrings.of(context))
                        : AnnaStrings.of(context).d3('newPage'),
                    onPressed: widget.visionBoardMode
                        ? _showVisionInsertMenu
                        : (pages.length >= 64 ? null : _addPage),
                    icon: Icon(widget.visionBoardMode
                        ? Icons.add_circle_outline
                        : Icons.add_box_outlined),
                  ),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      scrollDirection: Axis.horizontal,
                      children: [
                  IconButton(
                    tooltip: AnnaStrings.of(context).d3('undo'),
                    onPressed: undoAvailable ? _undoAction : null,
                    icon: const Icon(Icons.undo),
                  ),
                  IconButton(
                    tooltip: AnnaStrings.of(context).d3('redo'),
                    onPressed: redoAvailable ? _redoAction : null,
                    icon: const Icon(Icons.redo),
                  ),
                  IconButton(
                    tooltip: AnnaStrings.of(context).d3('textTool'),
                    onPressed: _addText,
                    icon: const Icon(Icons.text_fields_outlined),
                  ),
                  IconButton(
                    tooltip: AnnaStrings.of(context).d3('insertImage'),
                    onPressed: _addImage,
                    icon: const Icon(Icons.add_photo_alternate_outlined),
                  ),
                  if (widget.visionBoardMode)
                    PopupMenuButton<VisionBoardCollageStyle>(
                      key: const ValueKey('vision-board-collage-menu'),
                      tooltip: VisionBoardUiCopy.arrange(
                        AnnaStrings.of(context),
                      ),
                      enabled: page.imageElements.isNotEmpty,
                      icon: const Icon(Icons.dashboard_customize_outlined),
                      onSelected: _applyCollage,
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: VisionBoardCollageStyle.template,
                          child: Text(VisionBoardUiCopy.template(
                            AnnaStrings.of(context),
                          )),
                        ),
                        PopupMenuItem(
                          value: VisionBoardCollageStyle.grid,
                          child: Text(VisionBoardUiCopy.grid(
                            AnnaStrings.of(context),
                          )),
                        ),
                        PopupMenuItem(
                          value: VisionBoardCollageStyle.cascade,
                          child: Text(VisionBoardUiCopy.cascade(
                            AnnaStrings.of(context),
                          )),
                        ),
                      ],
                    ),
                  IconButton(
                    tooltip: AnnaStrings.of(context).d3('deleteSelection'),
                    onPressed: hasSelection ? _deleteSelection : null,
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
                  const SizedBox(width: 4),
                  PopupMenuButton<DiarySketchPaper>(
                    tooltip: AnnaStrings.of(context).d3('paper'),
                    initialValue: page.paper,
                    onSelected: (paper) {
                      _replacePage(
                        page.copyWith(paper: paper),
                        history: true,
                      );
                    },
                    itemBuilder: (_) => DiarySketchPaper.values
                        .map(
                          (paper) => PopupMenuItem(
                            value: paper,
                            child: Text(_paperLabel(paper, AnnaStrings.of(context))),
                          ),
                        )
                        .toList(),
                    child: Chip(
                      avatar:
                          const Icon(Icons.grid_4x4_outlined, size: 17),
                      label: Text(_paperLabel(page.paper, AnnaStrings.of(context))),
                    ),
                  ),
                  const SizedBox(width: 10),

                  if (!widget.visionBoardMode || pages.length > 1) ...[
                    Center(
                      child: Text(
                        '${pageIndex + 1}/${pages.length}',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                    IconButton(
                      tooltip: AnnaStrings.of(context).d3('previousPage'),
                      onPressed: pageIndex == 0 ? null : () => setState(() {
                        pageIndex--;
                        _clearSelection();
                        _resetGesturePreview();
                        _clearSelectionMoveBuffers();
                        if (!widget.visionBoardMode) {
                          _transform.value = Matrix4.identity();
                        }
                      }),
                      icon: const Icon(Icons.chevron_left),
                    ),
                    IconButton(
                      tooltip: AnnaStrings.of(context).d3('nextPage'),
                      onPressed: pageIndex >= pages.length - 1
                          ? null : () => setState(() {
                        pageIndex++;
                        _clearSelection();
                        _resetGesturePreview();
                        _clearSelectionMoveBuffers();
                        if (!widget.visionBoardMode) {
                          _transform.value = Matrix4.identity();
                        }
                      }),
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                  if (!widget.visionBoardMode) ...[
                    IconButton(
                      tooltip: AnnaStrings.of(context).d3('duplicatePage'),
                      onPressed: pages.length >= 64 ? null : _duplicatePage,
                      icon: const Icon(Icons.copy_all_outlined),
                    ),
                    IconButton(
                      tooltip: AnnaStrings.of(context).d3('deletePage'),
                      onPressed: _deletePage,
                      icon: const Icon(Icons.delete_outline),
                    ),
                  ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (tool != DiarySketchTool.select &&
                tool != DiarySketchTool.lasso &&
                tool != DiarySketchTool.hand)
              SizedBox(
                height: 84,
                child: Column(
                  children: [
                    SizedBox(
                      height: 42,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        itemCount: _colors.length,
                        separatorBuilder: (_, __) =>
                            const SizedBox(width: 7),
                        itemBuilder: (context, index) {
                          final value = _colors[index];
                          final selected = colorValue == value;
                          return Tooltip(
                            message: AnnaStrings.of(context).sketchColorName(index),
                            child: Semantics(
                              button: true,
                              selected: selected,
                              label: AnnaStrings.of(context).sketchColorSemantic(
                                AnnaStrings.of(context).sketchColorName(index),
                              ),
                              child: InkWell(
                                borderRadius: BorderRadius.circular(999),
                                onTap: () =>
                                    setState(() => colorValue = value),
                                child: Container(
                                  width: 29,
                                  height: 29,
                                  decoration: BoxDecoration(
                                    color: Color(value),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: selected
                                          ? Theme.of(context)
                                              .colorScheme
                                              .primary
                                          : Colors.transparent,
                                      width: 3,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                    SizedBox(
                      height: 42,
                      child: Row(
                        children: [
                          const SizedBox(width: 14),
                          const Icon(Icons.line_weight, size: 18),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Slider(
                            value: width.clamp(1, 14),
                            min: 1,
                            max: 14,
                            onChanged: (value) =>
                                setState(() => width = value),
                          ),
                        ),
                          const SizedBox(width: 10),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            _selectionControls(),
            if (tool == DiarySketchTool.hand)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
                child: Row(
                  children: [
                    const Icon(Icons.pinch_outlined, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        AnnaStrings.of(context).d3('sketchHint'),
                      ),
                    ),
                    TextButton(
                      onPressed: widget.visionBoardMode
                          ? _centerVisionViewport
                          : () => _transform.value = Matrix4.identity(),
                      child: Text(AnnaStrings.of(context).d3SketchReset),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                child: Center(
                  child: widget.visionBoardMode
                      ? _visionWorldViewport()
                      : AspectRatio(
                    aspectRatio: 3 / 4,
                    child: Material(
                      elevation: 2,
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(8),
                      clipBehavior: Clip.antiAlias,
                      child: InteractiveViewer(
                        transformationController: _transform,
                        minScale: 0.75,
                        maxScale: 5,
                        panEnabled: tool == DiarySketchTool.hand,
                        scaleEnabled: tool == DiarySketchTool.hand,
                        constrained: true,
                        child: LayoutBuilder(
                          builder: (context, constraints) {
                            final size = Size(
                              constraints.maxWidth,
                              constraints.maxHeight,
                            );
                            return GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTapDown: tool == DiarySketchTool.select
                                  ? (details) => setState(
                                        () => _selectAt(
                                          _point(
                                            details.localPosition,
                                            size,
                                          ),
                                        ),
                                      )
                                  : null,
                              onPanStart: tool == DiarySketchTool.hand
                                  ? null
                                  : (details) => _start(details, size),
                              onPanUpdate: tool == DiarySketchTool.hand
                                  ? null
                                  : (details) => _update(details, size),
                              onPanEnd: tool == DiarySketchTool.hand
                                  ? null
                                  : _end,
                              child: _canvas(size),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        ),
      ),
      ),
    );
  }
}

class DiarySketchPagePreview extends StatelessWidget {
  final DiarySketchPage page;
  final bool freeformFit;

  const DiarySketchPagePreview({
    super.key,
    required this.page,
    this.freeformFit = false,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(
          constraints.maxWidth,
          constraints.maxHeight,
        );
        final bounds = freeformFit
            ? VisionBoardWorld.contentBounds(page)
            : const Rect.fromLTWH(0, 0, 1, 1);
        final scale = freeformFit
            ? min(size.width / (bounds.width * VisionBoardWorld.unit),
                size.height / (bounds.height * VisionBoardWorld.unitY))
            : 1.0;
        final unitX = freeformFit
            ? VisionBoardWorld.unit * scale : size.width;
        final unitY = freeformFit
            ? VisionBoardWorld.unitY * scale : size.height;
        final origin = Offset(
          freeformFit ? size.width / 2 - bounds.center.dx * unitX : 0,
          freeformFit ? size.height / 2 - bounds.center.dy * unitY : 0,
        );
        return ColoredBox(
          color: Colors.white,
          child: Stack(
            fit: StackFit.expand,
            children: [
              CustomPaint(
                painter: DiarySketchPainter(
                  page: page,
                  worldOrigin: freeformFit ? origin : null,
                  worldUnit: unitX,
                  worldUnitY: unitY,
                ),
                child: const SizedBox.expand(),
              ),
              ...page.imageElements.map(
                (element) => Positioned(
                  left: origin.dx + element.x * unitX,
                  top: origin.dy + element.y * unitY,
                  width: element.width * unitX,
                  height: element.height * unitY,
                  child: DiaryMediaImage(
                    assetId: element.mediaAssetId,
                    fallbackBase64: element.imageBase64,
                    fit: BoxFit.cover,
                    empty: const SizedBox.shrink(),
                  ),
                ),
              ),
              ...page.textElements.map(
                (element) => Positioned(
                  left: origin.dx + element.x * unitX,
                  top: origin.dy + element.y * unitY,
                  child: Text(
                    element.text,
                    style: TextStyle(
                      color: Color(element.colorValue),
                      fontSize: freeformFit
                          ? (element.fontSize * scale).clamp(6, 26).toDouble()
                          : element.fontSize,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class DiarySketchPainter extends CustomPainter {
  final DiarySketchPage page;
  final DiarySketchStroke? activeStroke;
  final Set<int> selectedStrokeIndices;
  final List<DiarySketchPoint> lassoPoints;
  final int gestureRevision;
  final Offset? worldOrigin;
  final double worldUnit;
  final double worldUnitY;

  const DiarySketchPainter({
    required this.page,
    this.activeStroke,
    this.selectedStrokeIndices = const {},
    this.lassoPoints = const [],
    this.gestureRevision = 0,
    this.worldOrigin,
    this.worldUnit = VisionBoardWorld.unit,
    this.worldUnitY = VisionBoardWorld.unitY,
  });

  Offset _offset(DiarySketchPoint point, Size size) =>
      worldOrigin == null
          ? Offset(point.x * size.width, point.y * size.height)
          : worldOrigin! + Offset(point.x * worldUnit, point.y * worldUnitY);

  void _paintPaper(Canvas canvas, Size size) {
    if (worldOrigin != null) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()..color = const Color(0xFFFCFBFD),
      );
      // Keep ruled-paper guides for already-saved Vision Boards, too.
      // Generate guides only inside the viewport clip to avoid rendering
      // thousands of offscreen lines in an expanding scene.
      if (page.paper == DiarySketchPaper.ruled) {
        final visible = canvas.getDestinationClipBounds();
        final guide = Paint()
          ..color = const Color(0xFFD8DFEA).withValues(alpha: .60)
          ..strokeWidth = 1;
        const step = 42.0;
        final left = max(0.0, visible.left);
        final right = min(size.width, visible.right);
        final top = max(0.0, visible.top);
        final bottom = min(size.height, visible.bottom);
        for (var y = (top / step).floorToDouble() * step;
             y <= bottom; y += step) {
          canvas.drawLine(Offset(left, y), Offset(right, y), guide);
        }
      }
      // A bounded, soft dot pattern preserves performance even after a
      // large pan/zoom. Content itself is never clipped to this guide.
      if (page.paper == DiarySketchPaper.grid ||
          page.paper == DiarySketchPaper.dots) {
        final visible = canvas.getDestinationClipBounds();
        final ink = Paint()
          ..color = const Color(0xFFD8D5E1).withValues(alpha: .54)
          ..strokeWidth = 1;
        const step = 64.0;
        final left = (visible.left / step).floor() * step;
        final top = (visible.top / step).floor() * step;
        final right = min(visible.right, size.width);
        final bottom = min(visible.bottom, size.height);
        for (var x = left; x <= right; x += step) {
          for (var y = top; y <= bottom; y += step) {
            if (page.paper == DiarySketchPaper.grid) {
              if (y == top) {
                canvas.drawLine(Offset(x, top), Offset(x, bottom), ink);
              }
            } else {
              canvas.drawCircle(Offset(x, y), 1.5, ink);
            }
          }
        }
        if (page.paper == DiarySketchPaper.grid) {
          for (var y = top; y <= bottom; y += step) {
            canvas.drawLine(Offset(left, y), Offset(right, y), ink);
          }
        }
      }
      return;
    }
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final guide = Paint()
      ..color = const Color(0xFFD8DFEA).withValues(alpha: 0.55)
      ..strokeWidth = 1;

    switch (page.paper) {
      case DiarySketchPaper.plain:
        break;
      case DiarySketchPaper.ruled:
        for (double y = 28; y < size.height; y += 28) {
          canvas.drawLine(Offset(0, y), Offset(size.width, y), guide);
        }
      case DiarySketchPaper.grid:
        for (double y = 24; y < size.height; y += 24) {
          canvas.drawLine(Offset(0, y), Offset(size.width, y), guide);
        }
        for (double x = 24; x < size.width; x += 24) {
          canvas.drawLine(Offset(x, 0), Offset(x, size.height), guide);
        }
      case DiarySketchPaper.dots:
        for (double y = 20; y < size.height; y += 20) {
          for (double x = 20; x < size.width; x += 20) {
            canvas.drawCircle(Offset(x, y), 1.2, guide);
          }
        }
    }
  }

  void _drawStroke(
    Canvas canvas,
    Size size,
    DiarySketchStroke stroke, {
    bool selected = false,
  }) {
    if (stroke.points.isEmpty) return;
    final color = Color(stroke.colorValue);
    final baseWidth = stroke.tool == DiarySketchTool.eraser
        ? stroke.width * 2.8
        : stroke.width;

    if (selected && stroke.tool != DiarySketchTool.eraser) {
      final highlight = Paint()
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke
        ..strokeWidth = baseWidth + 5
        ..color = const Color(0xFF7C6FE3).withValues(alpha: 0.28);
      _drawStrokeWithPaint(canvas, size, stroke, highlight);
    }

    final paint = Paint()
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke
      ..strokeWidth = baseWidth
      ..color = stroke.tool == DiarySketchTool.highlighter
          ? color.withValues(alpha: 0.28)
          : color;

    if (stroke.tool == DiarySketchTool.eraser) {
      paint.blendMode = BlendMode.clear;
    }
    _drawStrokeWithPaint(canvas, size, stroke, paint);
  }

  void _drawStrokeWithPaint(
    Canvas canvas,
    Size size,
    DiarySketchStroke stroke,
    Paint paint,
  ) {
    if (stroke.tool == DiarySketchTool.line ||
        stroke.tool == DiarySketchTool.rectangle ||
        stroke.tool == DiarySketchTool.ellipse ||
        stroke.tool == DiarySketchTool.arrow) {
      if (stroke.points.length < 2) return;
      final first = _offset(stroke.points.first, size);
      final last = _offset(stroke.points.last, size);
      if (stroke.tool == DiarySketchTool.line ||
          stroke.tool == DiarySketchTool.arrow) {
        canvas.drawLine(first, last, paint);
        if (stroke.tool == DiarySketchTool.arrow) {
          final left = VisionBoardWorld.arrowWing(first, last);
          final right = VisionBoardWorld.arrowWing(first, last, left: false);
          canvas.drawLine(last, left, paint);
          canvas.drawLine(last, right, paint);
        }
      } else {
        final rect = Rect.fromPoints(first, last);
        if (stroke.tool == DiarySketchTool.rectangle) {
          canvas.drawRect(rect, paint);
        } else {
          canvas.drawOval(rect, paint);
        }
      }
      return;
    }

    if (stroke.points.length == 1) {
      final p = _offset(stroke.points.first, size);
      canvas.drawCircle(
        p,
        paint.strokeWidth / 2,
        paint..style = PaintingStyle.fill,
      );
      return;
    }

    final path = Path();
    final first = _offset(stroke.points.first, size);
    path.moveTo(first.dx, first.dy);
    for (final point in stroke.points.skip(1)) {
      final p = _offset(point, size);
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(path, paint);
  }

  @override
  void paint(Canvas canvas, Size size) {
    _paintPaper(canvas, size);
    canvas.saveLayer(
      worldOrigin == null ? Offset.zero & size : canvas.getDestinationClipBounds(),
      Paint(),
    );
    for (var index = 0; index < page.strokes.length; index++) {
      _drawStroke(
        canvas,
        size,
        page.strokes[index],
        selected: selectedStrokeIndices.contains(index),
      );
    }
    if (activeStroke != null) {
      _drawStroke(canvas, size, activeStroke!);
    }

    if (lassoPoints.length > 1) {
      final lassoPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = const Color(0xFF7C6FE3);
      final path = Path();
      final first = _offset(lassoPoints.first, size);
      path.moveTo(first.dx, first.dy);
      for (final point in lassoPoints.skip(1)) {
        final p = _offset(point, size);
        path.lineTo(p.dx, p.dy);
      }
      canvas.drawPath(path, lassoPaint);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant DiarySketchPainter oldDelegate) {
    return oldDelegate.page != page ||
        oldDelegate.activeStroke != activeStroke ||
        oldDelegate.gestureRevision != gestureRevision ||
        oldDelegate.worldOrigin != worldOrigin ||
        oldDelegate.worldUnit != worldUnit ||
        oldDelegate.worldUnitY != worldUnitY ||
        !setEquals(
          oldDelegate.selectedStrokeIndices,
          selectedStrokeIndices,
        ) ||
        !listEquals(oldDelegate.lassoPoints, lassoPoints);
  }
}
