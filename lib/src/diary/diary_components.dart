part of '../../main.dart';

Future<Uint8List> _compressDiaryImageBytes(
  Uint8List bytes, {
  int maxSide = 1600,
  int quality = 82,
  int fallbackMaxSide = 1280,
  int fallbackQuality = 76,
  int maxEncodedBytes = 2 * 1024 * 1024,
}) async {
  if (bytes.isEmpty) return bytes;

  try {
    final compressed = await FlutterImageCompress.compressWithList(
      bytes,
      minWidth: maxSide,
      minHeight: maxSide,
      quality: quality,
      format: CompressFormat.jpeg,
    );
    if (compressed.isEmpty) return Uint8List.fromList(bytes);
    if (compressed.lengthInBytes <= maxEncodedBytes) return compressed;

    final fallback = await FlutterImageCompress.compressWithList(
      bytes,
      minWidth: fallbackMaxSide,
      minHeight: fallbackMaxSide,
      quality: fallbackQuality,
      format: CompressFormat.jpeg,
    );
    return fallback.isEmpty ? compressed : fallback;
  } catch (_) {
    // Preserve the source bytes if native compression is unavailable.
    return Uint8List.fromList(bytes);
  }
}

Future<Uint8List?> _pickCompressedDiaryImageBytes(
  ImageSource source, {
  int maxSide = 1600,
  int quality = 82,
  int fallbackMaxSide = 1280,
  int fallbackQuality = 76,
  int maxEncodedBytes = 2 * 1024 * 1024,
}) async {
  final picked = await ImagePicker().pickImage(
    source: source,
    requestFullMetadata: false,
  );
  if (picked == null) return null;

  final bytes = await picked.readAsBytes();
  if (bytes.isEmpty) return null;

  return _compressDiaryImageBytes(
    Uint8List.fromList(bytes),
    maxSide: maxSide,
    quality: quality,
    fallbackMaxSide: fallbackMaxSide,
    fallbackQuality: fallbackQuality,
    maxEncodedBytes: maxEncodedBytes,
  );
}

Future<Uint8List> _diaryThumbnailBytes(Uint8List bytes) async {
  try {
    final thumbnail = await FlutterImageCompress.compressWithList(
      bytes,
      minWidth: 420,
      minHeight: 420,
      quality: 46,
      format: CompressFormat.jpeg,
    );
    if (thumbnail.isNotEmpty) return thumbnail;
  } catch (_) {}
  return Uint8List.fromList(bytes);
}

String _formatVoiceDuration(int milliseconds) {
  final duration = Duration(milliseconds: max(0, milliseconds));
  final minutes = duration.inMinutes;
  final seconds = duration.inSeconds.remainder(60);
  return '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
}

class _VoiceCapture {
  final Uint8List bytes;
  final int durationMs;
  final String mimeType;

  const _VoiceCapture({
    required this.bytes,
    required this.durationMs,
    required this.mimeType,
  });
}

class _VoiceRecordingDialog extends StatefulWidget {
  final DateTime startedAt;

  const _VoiceRecordingDialog({required this.startedAt});

  @override
  State<_VoiceRecordingDialog> createState() => _VoiceRecordingDialogState();
}

class _VoiceRecordingDialogState extends State<_VoiceRecordingDialog> {
  Timer? _timer;
  int _elapsedMs = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => _refresh(),
    );
  }

  void _refresh() {
    if (!mounted) return;
    setState(() {
      _elapsedMs = DateTime.now().difference(widget.startedAt).inMilliseconds;
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.mic, color: Colors.red),
          const SizedBox(width: 10),
          Text(AnnaStrings.of(context).d3('recording')),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _formatVoiceDuration(_elapsedMs),
            style: Theme.of(context).textTheme.displaySmall?.copyWith(
                  fontWeight: FontWeight.w900,
                ),
          ),
          const SizedBox(height: 12),
          const LinearProgressIndicator(),
          const SizedBox(height: 12),
          Text(
            AnnaStrings.of(context).d3('audioStays'),
            textAlign: TextAlign.center,
          ),
        ],
      ),
      actions: [
        TextButton.icon(
          onPressed: () => Navigator.pop(context, false),
          icon: const Icon(Icons.delete_outline),
          label: Text(AnnaStrings.of(context).cancel),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.pop(context, true),
          icon: const Icon(Icons.stop_circle_outlined),
          label: Text(AnnaStrings.of(context).d3('stop')),
        ),
      ],
    );
  }
}

Future<_VoiceCapture?> _captureVoiceClip(BuildContext context) async {
  if (kIsWeb) {
    final file = await FilePicker.pickFile(
      type: FileType.audio,
      dialogTitle: AnnaStrings.of(context).d3('chooseVoiceNote'),
    );
    if (file == null) return null;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) return null;
    return _VoiceCapture(
      bytes: Uint8List.fromList(bytes),
      durationMs: 0,
      mimeType: 'audio/*',
    );
  }

  try {
    await VoiceDiaryService.instance.startRecording();
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AnnaStrings.of(context).d3('microphonePermission'),
          ),
        ),
      );
    }
    return null;
  }

  if (!context.mounted) {
    await VoiceDiaryService.instance.cancelRecording();
    return null;
  }

  final startedAt = DateTime.now();
  final save = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _VoiceRecordingDialog(startedAt: startedAt),
      ) ??
      false;

  if (!save) {
    await VoiceDiaryService.instance.cancelRecording();
    return null;
  }

  try {
    final bytes = await VoiceDiaryService.instance.stopRecording();
    return _VoiceCapture(
      bytes: bytes,
      durationMs: DateTime.now().difference(startedAt).inMilliseconds,
      mimeType: 'audio/mp4',
    );
  } catch (_) {
    await VoiceDiaryService.instance.cancelRecording();
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AnnaStrings.of(context).d3('recordingNotSaved'))),
      );
    }
    return null;
  }
}

Future<Uint8List?> _readDiaryMediaBytes({
  String assetId = '',
  String fallbackBase64 = '',
}) async {
  if (assetId.isNotEmpty) {
    final stored = await MediaAssetStore.instance.read(assetId);
    if (stored != null) return stored;
  }
  if (fallbackBase64.isNotEmpty) {
    try {
      return base64Decode(fallbackBase64);
    } catch (_) {}
  }
  return null;
}

class DiaryMediaImage extends StatefulWidget {
  final String assetId;
  final String fallbackBase64;
  final BoxFit fit;
  final int? cacheWidth;
  final Widget? empty;

  const DiaryMediaImage({
    super.key,
    this.assetId = '',
    this.fallbackBase64 = '',
    this.fit = BoxFit.cover,
    this.cacheWidth,
    this.empty,
  });

  @override
  State<DiaryMediaImage> createState() => _DiaryMediaImageState();
}

class _DiaryMediaImageState extends State<DiaryMediaImage> {
  late Future<Uint8List?> _future = _load();

  Future<Uint8List?> _load() => _readDiaryMediaBytes(
        assetId: widget.assetId,
        fallbackBase64: widget.fallbackBase64,
      );

  @override
  void didUpdateWidget(covariant DiaryMediaImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.assetId != widget.assetId ||
        oldWidget.fallbackBase64 != widget.fallbackBase64) {
      _future = _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _future,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            );
          }
          return widget.empty ??
              const Center(child: Icon(Icons.broken_image_outlined));
        }
        return Image.memory(
          bytes,
          fit: widget.fit,
          width: double.infinity,
          height: double.infinity,
          cacheWidth: widget.cacheWidth,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) =>
              widget.empty ??
              const Center(child: Icon(Icons.broken_image_outlined)),
        );
      },
    );
  }
}

Future<ImageSource?> _chooseDiaryImageSource(BuildContext context) =>
    showModalBottomSheet<ImageSource>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              title: Text(
                AnnaStrings.of(context).d3('addPhoto'),
                style: const TextStyle(fontWeight: FontWeight.w900),
              ),
              subtitle: Text(
                AnnaStrings.of(context).d3('optimizedPhoto'),
              ),
            ),
            ListTile(
              leading: const CircleAvatar(
                child: Icon(Icons.photo_camera_outlined),
              ),
              title: Text(AnnaStrings.of(context).d3('takePhoto')),
              onTap: () =>
                  Navigator.pop(sheetContext, ImageSource.camera),
            ),
            ListTile(
              leading: const CircleAvatar(
                child: Icon(Icons.photo_library_outlined),
              ),
              title: Text(AnnaStrings.of(context).d3('chooseGallery')),
              onTap: () =>
                  Navigator.pop(sheetContext, ImageSource.gallery),
            ),
          ],
        ),
      ),
    );

class FocusWritingScreen extends StatefulWidget {
  final String initialText;
  final String title;

  const FocusWritingScreen({
    super.key,
    required this.initialText,
    required this.title,
  });

  @override
  State<FocusWritingScreen> createState() => _FocusWritingScreenState();
}

class _FocusWritingScreenState extends State<FocusWritingScreen> {
  late final TextEditingController controller;

  @override
  void initState() {
    super.initState();
    controller = TextEditingController(text: widget.initialText)
      ..addListener(_refreshCount);
  }

  void _refreshCount() {
    if (mounted) setState(() {});
  }

  int get wordCount {
    final value = controller.text.trim();
    if (value.isEmpty) return 0;
    return value.split(RegExp(r'\s+')).where((word) => word.isNotEmpty).length;
  }

  @override
  void dispose() {
    controller
      ..removeListener(_refreshCount)
      ..dispose();
    super.dispose();
  }

  void _returnText() {
    Navigator.pop(context, controller.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: AnnaStrings.of(context).d3('backToEditor'),
          onPressed: _returnText,
          icon: const Icon(Icons.arrow_back),
        ),
        title: Text(widget.title),
        actions: [
          TextButton.icon(
            onPressed: _returnText,
            icon: const Icon(Icons.check),
            label: Text(AnnaStrings.of(context).d3('done')),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(22, 10, 22, 12),
              child: Column(
                children: [
                  Expanded(
                    child: TextField(
                      controller: controller,
                      autofocus: true,
                      expands: true,
                      minLines: null,
                      maxLines: null,
                      textAlignVertical: TextAlignVertical.top,
                      textCapitalization: TextCapitalization.sentences,
                      keyboardType: TextInputType.multiline,
                      style: theme.textTheme.titleMedium?.copyWith(
                        height: 1.55,
                      ),
                      decoration: InputDecoration(
                        hintText:
                            AnnaStrings.of(context).d3('focusHint'),
                        border: InputBorder.none,
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  Padding(
                    padding: const EdgeInsets.only(top: 9),
                    child: Row(
                      children: [
                        const Icon(Icons.fullscreen, size: 18),
                        const SizedBox(width: 7),
                        Text(AnnaStrings.of(context).d3('writingMode')),
                        const Spacer(),
                        Text(
                          AnnaStrings.of(context).d3Format(
                            'wordCount',
                            {
                              'words': wordCount,
                              'chars': controller.text.runes.length,
                            },
                          ),
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<String?> showDiaryNoteEditor(
  BuildContext context, {
  String initialText = '',
  bool editing = false,
}) => showDialog<String>(
      context: context,
      builder: (_) => _DiaryNoteEditorDialog(
        initialText: initialText,
        editing: editing,
      ),
    );

/// Own the controller for the *route's* lifetime. Future returned by
/// showDialog completes before the reverse transition removes its TextField.
class _DiaryNoteEditorDialog extends StatefulWidget {
  final String initialText;
  final bool editing;

  const _DiaryNoteEditorDialog({
    required this.initialText,
    required this.editing,
  });

  @override
  State<_DiaryNoteEditorDialog> createState() => _DiaryNoteEditorDialogState();
}

class _DiaryNoteEditorDialogState extends State<_DiaryNoteEditorDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = AnnaStrings.of(context);
    final title = widget.editing ? strings.d3('editNote') : strings.d3('newNote');
    final editorial = AnnaOrganicPastel.enabled(context);
    return AlertDialog(
      backgroundColor: editorial ? AnnaOrganicPastel.surface(context) : null,
      shape: editorial
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
              side: BorderSide(color: AnnaEditorialColors.of(context).border),
            )
          : null,
      title: Text(
        title,
        style: editorial
            ? AnnaJournalTypography.editorial(context, size: 24)
            : null,
      ),
      content: TextField(
        controller: _controller,
        autofocus: true,
        minLines: 5,
        maxLines: 12,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
          hintText: strings.d3('noteHint'),
          filled: editorial,
          fillColor: editorial
              ? Theme.of(context).colorScheme.surface
              : null,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(editorial ? 16 : 4),
          ),
          focusedBorder: editorial
              ? OutlineInputBorder(
                  borderRadius: BorderRadius.circular(16),
                  borderSide: BorderSide(
                    color: Theme.of(context).colorScheme.primary,
                    width: 1.5,
                  ),
                )
              : null,
        ),
      ),
      actions: [
        TextButton.icon(
          onPressed: () async {
            final focused = await Navigator.of(context).push<String>(
              MaterialPageRoute(
                fullscreenDialog: true,
                builder: (_) => FocusWritingScreen(
                  initialText: _controller.text,
                  title: title,
                ),
              ),
            );
            if (!mounted || focused == null) return;
            _controller
              ..text = focused
              ..selection = TextSelection.collapsed(offset: focused.length);
          },
          icon: const Icon(Icons.fullscreen),
          label: Text(strings.d3('writeFullscreen')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(strings.cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: Text(strings.save),
        ),
      ],
    );
  }
}

Future<String?> showDiaryCaptionEditor(
  BuildContext context, {
  String initialText = '',
  bool adding = false,
}) async {
  final controller = TextEditingController(text: initialText);
  final value = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(adding ? AnnaStrings.of(context).d3('addToDiary') : AnnaStrings.of(context).d3('caption')),
      content: TextField(
        controller: controller,
        autofocus: true,
        minLines: adding ? 1 : 2,
        maxLines: 5,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
          hintText: adding
              ? AnnaStrings.of(context).d3('optionalCaption')
              : AnnaStrings.of(context).d3('captionHint'),
          border: const OutlineInputBorder(),
        ),
      ),
      actions: [
        if (adding)
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, ''),
            child: Text(AnnaStrings.of(context).d3('withoutText')),
          )
        else
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(AnnaStrings.of(context).cancel),
          ),
        FilledButton(
          onPressed: () => Navigator.pop(
            dialogContext,
            controller.text.trim(),
          ),
          child: Text(adding ? AnnaStrings.of(context).add : AnnaStrings.of(context).save),
        ),
      ],
    ),
  );
  controller.dispose();
  return value;
}

/// Visible beside each private note: proposals are not persisted or tagged
/// until the user confirms the existing canonical tag editor's Save action.
/// Limit to a maximum of four already-computed, account-scoped candidates.
class Cap0160InlineTagSuggestions extends StatelessWidget {
  const Cap0160InlineTagSuggestions({
    super.key,
    required this.proposals,
    required this.languageCode,
    required this.onSelected,
  });

  final List<Cap0160TagSuggestion> proposals;
  final String languageCode;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    if (proposals.isEmpty) return const SizedBox.shrink();
    final title = switch (languageCode) {
      'en' => 'Suggested tags',
      'es' => 'Etiquetas sugeridas',
      'fr' => 'Tags suggérés',
      'pt' => 'Etiquetas sugeridas',
      _ => 'Tag suggeriti',
    };
    final guidance = switch (languageCode) {
      'en' => 'Choose a tag, then Save to confirm',
      'es' => 'Elige una etiqueta y guarda para confirmar',
      'fr' => 'Choisissez un tag puis enregistrez',
      'pt' => 'Escolhe uma etiqueta e guarda para confirmar',
      _ => 'Tocca un tag e premi Salva per confermare',
    };
    return Column(
      key: const ValueKey('cap0160-inline-suggestions'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title, style: Theme.of(context).textTheme.labelSmall),
        const SizedBox(height: 3),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: [
            for (final proposal in proposals.take(Cap0160TagSuggester.maxSuggestionCount))
              Tooltip(
                message: guidance,
                child: ActionChip(
                  key: ValueKey('cap0160-inline-${proposal.tag}'),
                  avatar: const Icon(Icons.add, size: 16),
                  label: Text('#${proposal.tag}'),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => onSelected(proposal.tag),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

Future<List<String>?> showOrganizationTagsEditor(
  BuildContext context, {
  required List<String> initialTags,
  List<String> suggestions = const [],
  List<Cap0160TagSuggestion> offlineProposals = const [],
}) =>
    showDialog<List<String>>(
      context: context,
      builder: (_) => _OrganizationTagsEditorDialog(
        initialTags: initialTags,
        suggestions: suggestions,
        offlineProposals: offlineProposals,
      ),
    );

/// A dialog owns its editing controller for the *route's* lifetime.
/// The showDialog future resolves before reverse animation completes; callers
/// must never dispose the TextEditingController as soon as Navigator.pop fires.
class _OrganizationTagsEditorDialog extends StatefulWidget {
  const _OrganizationTagsEditorDialog({
    required this.initialTags,
    required this.suggestions,
    required this.offlineProposals,
  });

  final List<String> initialTags;
  final List<String> suggestions;
  final List<Cap0160TagSuggestion> offlineProposals;

  @override
  State<_OrganizationTagsEditorDialog> createState() =>
      _OrganizationTagsEditorDialogState();
}

class _OrganizationTagsEditorDialogState
    extends State<_OrganizationTagsEditorDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialTags.join(', '));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final suggestions = widget.suggestions;
    final offlineProposals = widget.offlineProposals;
    return AlertDialog(
      scrollable: true,
      title: Text(AnnaStrings.of(context).tags),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: AnnaStrings.of(context).d3('commaTags'),
              hintText: AnnaStrings.of(context).d3('tagsHint'),
              border: const OutlineInputBorder(),
            ),
          ),
          if (suggestions.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              AnnaStrings.of(context).d3('alreadyUsed'),
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: suggestions.take(10).map((tag) {
                return ActionChip(
                  label: Text(tag),
                  onPressed: () {
                    final current = normalizeOrganizationTags(
                      controller.text.split(','),
                    );
                    if (!current.any(
                      (value) => value.toLowerCase() == tag.toLowerCase(),
                    )) {
                      current.add(tag);
                      controller.text = current.join(', ');
                      controller.selection = TextSelection.collapsed(
                        offset: controller.text.length,
                      );
                    }
                  },
                );
              }).toList(),
            ),
          ],
          if (offlineProposals.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              switch (AnnaStrings.of(context).languageCode) {
                'en' => 'Offline tag suggestions',
                'es' => 'Etiquetas sugeridas sin conexión',
                'fr' => 'Tags suggérés hors ligne',
                'pt' => 'Etiquetas sugeridas offline',
                _ => 'Tag suggeriti offline',
              },
              style: Theme.of(context).textTheme.labelLarge,
            ),
            const SizedBox(height: 4),
            Text(
              switch (AnnaStrings.of(context).languageCode) {
                'en' => 'Tap to add to the draft. Save to confirm.',
                'es' => 'Toca para añadir al borrador. Guarda para confirmar.',
                'fr' => 'Touchez pour ajouter au brouillon. Enregistrez pour confirmer.',
                'pt' => 'Toque para adicionar ao rascunho. Guarde para confirmar.',
                _ => 'Tocca per aggiungere alla bozza. Salva per confermare.',
              },
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: offlineProposals.map((proposal) => ActionChip(
                key: ValueKey('cap0160-chip-${proposal.tag}'),
                label: Text(proposal.tag),
                onPressed: () {
                  final current = normalizeOrganizationTags(
                    controller.text.split(','),
                  );
                  if (current.length >= 12 ||
                      current.any((tag) => organizationTagComparisonKey(tag) ==
                          organizationTagComparisonKey(proposal.tag))) {
                    return;
                  }
                  controller.text = [...current, proposal.tag].join(', ');
                  controller.selection = TextSelection.collapsed(
                    offset: controller.text.length,
                  );
                  // The chip only updates a temporary TextEditingController.
                  // The canonical writer is outside the dialog's Save action.
                },
              )).toList(growable: false),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(AnnaStrings.of(context).cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
            context,
            normalizeOrganizationTags(controller.text.split(',')),
          ),
          child: Text(AnnaStrings.of(context).save),
        ),
      ],
    );
  }
}


Future<List<DiaryPlaceReference>?> showDiaryPlacesEditor(
  BuildContext context, {
  required List<DiaryPlaceReference> initialPlaces,
  List<String> suggestions = const [],
}) async {
  final nameController = TextEditingController();
  final latitudeController = TextEditingController();
  final longitudeController = TextEditingController();
  final places = <DiaryPlaceReference>[...initialPlaces];
  String? validationError;

  final result = await showDialog<List<DiaryPlaceReference>>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (context, setDialogState) {
        void addPlace() {
          final name = nameController.text.trim();
          if (name.isEmpty) {
            setDialogState(() => validationError = AnnaStrings.of(context).d3('placeNameRequired'));
            return;
          }

          final latText = latitudeController.text.trim().replaceAll(',', '.');
          final lonText = longitudeController.text.trim().replaceAll(',', '.');
          final hasLat = latText.isNotEmpty;
          final hasLon = lonText.isNotEmpty;
          final lat = hasLat ? double.tryParse(latText) : null;
          final lon = hasLon ? double.tryParse(lonText) : null;
          if (hasLat != hasLon ||
              (hasLat &&
                  (lat == null ||
                      lon == null ||
                      lat < -90 ||
                      lat > 90 ||
                      lon < -180 ||
                      lon > 180))) {
            setDialogState(
              () => validationError =
                  AnnaStrings.of(context).d3('invalidCoordinates'),
            );
            return;
          }

          final key = name.toLowerCase();
          places.removeWhere((place) => place.normalizedName == key);
          places.add(
            DiaryPlaceReference(
              name: name,
              latitude: lat,
              longitude: lon,
            ),
          );
          if (places.length > 6) places.removeAt(0);
          nameController.clear();
          latitudeController.clear();
          longitudeController.clear();
          setDialogState(() => validationError = null);
        }

        return AlertDialog(
          title: Text(AnnaStrings.of(context).d3('places')),
          content: SingleChildScrollView(
            child: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (places.isNotEmpty) ...[
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: places
                          .map(
                            (place) => InputChip(
                              avatar: const Icon(Icons.place_outlined, size: 16),
                              label: Text(place.name),
                              tooltip: place.hasCoordinates
                                  ? '${place.latitude!.toStringAsFixed(5)}, ${place.longitude!.toStringAsFixed(5)}'
                                  : null,
                              onDeleted: () => setDialogState(
                                () => places.remove(place),
                              ),
                            ),
                          )
                          .toList(),
                    ),
                    const SizedBox(height: 14),
                  ],
                  TextField(
                    controller: nameController,
                    autofocus: places.isEmpty,
                    textCapitalization: TextCapitalization.words,
                    decoration: InputDecoration(
                      labelText: AnnaStrings.of(context).d3('placeName'),
                      hintText: AnnaStrings.of(context).d3('placeHint'),
                      prefixIcon: const Icon(Icons.place_outlined),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                  if (suggestions.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: suggestions
                          .where(
                            (name) => !places.any(
                              (place) =>
                                  place.normalizedName ==
                                  name.trim().toLowerCase(),
                            ),
                          )
                          .take(8)
                          .map(
                            (name) => ActionChip(
                              label: Text(name),
                              onPressed: () {
                                nameController.text = name;
                                nameController.selection =
                                    TextSelection.collapsed(
                                  offset: nameController.text.length,
                                );
                              },
                            ),
                          )
                          .toList(),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: latitudeController,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                            signed: true,
                          ),
                          decoration: InputDecoration(
                            labelText: AnnaStrings.of(context).d3('latitude'),
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: longitudeController,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                            signed: true,
                          ),
                          decoration: InputDecoration(
                            labelText: AnnaStrings.of(context).d3('longitude'),
                            border: const OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: addPlace,
                      icon: const Icon(Icons.add_location_alt_outlined),
                      label: Text(AnnaStrings.of(context).d3('addPlace')),
                    ),
                  ),
                  if (validationError != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      validationError!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(AnnaStrings.of(context).cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                dialogContext,
                List<DiaryPlaceReference>.unmodifiable(places),
              ),
              child: Text(AnnaStrings.of(context).save),
            ),
          ],
        );
      },
    ),
  );

  nameController.dispose();
  latitudeController.dispose();
  longitudeController.dispose();
  return result;
}

Future<bool> confirmDiaryContentDelete(
  BuildContext context, {
  bool movesToTrash = false,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(AnnaStrings.of(dialogContext).d3('deleteDiary')),
        content: Text(
          movesToTrash
              ? AnnaStrings.of(dialogContext).d3('deleteDiaryTrashBody')
              : AnnaStrings.of(dialogContext).d3('deleteDiaryDayBody'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(AnnaStrings.of(context).cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(AnnaStrings.of(context).delete),
          ),
        ],
      ),
    ) ??
    false;

enum DiaryContentKind { note, photo, sketch, voice }

extension DiaryContentKindUi on DiaryContentKind {
  String localizedLabel(AnnaStrings strings) => switch (this) {
        DiaryContentKind.note => strings.d3('note'),
        DiaryContentKind.photo => strings.d3('photoLabel'),
        DiaryContentKind.sketch => strings.v100Sketch,
        DiaryContentKind.voice => strings.d3('voice'),
      };

  IconData get icon => switch (this) {
        DiaryContentKind.note => Icons.sticky_note_2_outlined,
        DiaryContentKind.photo => Icons.photo_outlined,
        DiaryContentKind.sketch => Icons.draw_outlined,
        DiaryContentKind.voice => Icons.mic_none_outlined,
      };
}

class DiaryComposerSection extends StatelessWidget {
  final String title;
  final String subtitle;
  final String memoriesLabel;
  final String emptyText;
  final VoidCallback onMemories;
  final VoidCallback onAddNote;
  final VoidCallback onAddSketch;
  final VoidCallback? onAddVisionBoard;
  final VoidCallback onAddPhoto;
  final VoidCallback? onAddVoice;
  final VoidCallback? onTemplates;
  final bool photoBusy;
  final bool voiceBusy;
  final List<Widget> children;

  const DiaryComposerSection({
    super.key,
    required this.title,
    required this.subtitle,
    required this.memoriesLabel,
    required this.emptyText,
    required this.onMemories,
    required this.onAddNote,
    required this.onAddSketch,
    this.onAddVisionBoard,
    required this.onAddPhoto,
    this.onAddVoice,
    this.onTemplates,
    required this.photoBusy,
    this.voiceBusy = false,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    return SimpleCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 18,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: onMemories,
                icon: const Icon(Icons.photo_library_outlined, size: 18),
                label: Text(memoriesLabel),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              FilledButton.tonalIcon(
                onPressed: onAddNote,
                icon: const Icon(Icons.sticky_note_2_outlined),
                label: Text(AnnaStrings.of(context).d3('note')),
              ),
              FilledButton.tonalIcon(
                onPressed: onAddSketch,
                icon: const Icon(Icons.draw_outlined),
                label: Text(AnnaStrings.of(context).v100Sketch),
              ),
              if (onAddVisionBoard != null)
                FilledButton.tonalIcon(
                  key: const ValueKey('vision-board-create'),
                  onPressed: onAddVisionBoard,
                  icon: const Icon(Icons.dashboard_customize_outlined),
                  label: Text(VisionBoardUiCopy.add(AnnaStrings.of(context))),
                ),
              if (onAddVoice != null)
                FilledButton.tonalIcon(
                  onPressed: voiceBusy ? null : onAddVoice,
                  icon: voiceBusy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.mic_none_outlined),
                  label: Text(AnnaStrings.of(context).d3('voice')),
                ),
              FilledButton.tonalIcon(
                onPressed: photoBusy ? null : onAddPhoto,
                icon: photoBusy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.add_photo_alternate_outlined),
                label: Text(AnnaStrings.of(context).d3('photoLabel')),
              ),
              if (onTemplates != null)
                FilledButton.tonalIcon(
                  onPressed: onTemplates,
                  icon: const Icon(Icons.library_books_outlined),
                  label: Text(AnnaStrings.of(context).d3('templates')),
                ),
            ],
          ),
          if (children.isEmpty) ...[
            const SizedBox(height: 14),
            Text(emptyText),
          ] else ...[
            const SizedBox(height: 14),
            ...children,
          ],
        ],
      ),
    );
  }
}

class DiaryContentCard extends StatelessWidget {
  final DiaryContentKind kind;
  final String title;
  final String subtitle;
  final Widget? preview;
  final VoidCallback onOpen;
  final VoidCallback? onEdit;
  final VoidCallback? onEditCaption;
  final VoidCallback? onReplacePhoto;
  final VoidCallback? onPeople;
  final VoidCallback? onPlaces;
  final VoidCallback? onConnections;
  final VoidCallback? onPin;
  final VoidCallback? onArchive;
  final VoidCallback? onTags;
  final VoidCallback? onCopyToNotes;
  final VoidCallback? onCopyToLifeBridge;
  final VoidCallback? onSendToWonderlog;
  final VoidCallback? onDelete;
  final Widget? footer;
  final Widget? statusIcon;
  final bool pinned;
  final bool archived;

  const DiaryContentCard({
    super.key,
    required this.kind,
    required this.title,
    required this.subtitle,
    required this.onOpen,
    this.onDelete,
    this.preview,
    this.onEdit,
    this.onEditCaption,
    this.onReplacePhoto,
    this.onPeople,
    this.onPlaces,
    this.onConnections,
    this.onPin,
    this.onArchive,
    this.onTags,
    this.onCopyToNotes,
    this.onCopyToLifeBridge,
    this.onSendToWonderlog,
    this.footer,
    this.statusIcon,
    this.pinned = false,
    this.archived = false,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 9),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          if (preview != null)
            AspectRatio(
              aspectRatio: 16 / 10,
              child: InkWell(
                onTap: onOpen,
                child: preview!,
              ),
            ),
          ListTile(
            leading: CircleAvatar(child: Icon(kind.icon)),
            title: Text(
              title,
              maxLines: kind == DiaryContentKind.note ? 4 : 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            subtitle: Text(
              subtitle,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
            onTap: onOpen,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (statusIcon != null) ...[
                  statusIcon!,
                  const SizedBox(width: 2),
                ],
                PopupMenuButton<String>(
                  tooltip: AnnaStrings.of(context).d3Format(
                    'actionsFor',
                    {'kind': kind.localizedLabel(AnnaStrings.of(context)).toLowerCase()},
                  ),
                  onSelected: (value) {
                    if (value == 'edit') onEdit?.call();
                    if (value == 'caption') onEditCaption?.call();
                    if (value == 'replace') onReplacePhoto?.call();
                    if (value == 'pin') onPin?.call();
                    if (value == 'archive') onArchive?.call();
                    if (value == 'tags') onTags?.call();
                    if (value == 'people') onPeople?.call();
                    if (value == 'places') onPlaces?.call();
                    if (value == 'connections') onConnections?.call();
                    if (value == 'notes') onCopyToNotes?.call();
                    if (value == 'life_bridge') onCopyToLifeBridge?.call();
                    if (value == 'wonderlog') onSendToWonderlog?.call();
                    if (value == 'delete') onDelete?.call();
                  },
                  itemBuilder: (_) => [
                    if (kind != DiaryContentKind.photo && onEdit != null)
                      PopupMenuItem(
                        value: 'edit',
                        child: Text(AnnaStrings.of(context).d3('edit')),
                      ),
                    if (kind == DiaryContentKind.photo &&
                        onEditCaption != null)
                      PopupMenuItem(
                        value: 'caption',
                        child: Text(AnnaStrings.of(context).d3('editCaption')),
                      ),
                    if (kind == DiaryContentKind.photo &&
                        onReplacePhoto != null)
                      PopupMenuItem(
                        value: 'replace',
                        child: Text(AnnaStrings.of(context).d3('replacePhoto')),
                      ),
                    if (onPin != null)
                      PopupMenuItem(
                        value: 'pin',
                        child: Text(pinned ? AnnaStrings.of(context).unpin : AnnaStrings.of(context).pin),
                      ),
                    if (onTags != null)
                      PopupMenuItem(
                        value: 'tags',
                        child: Text(AnnaStrings.of(context).tags),
                      ),
                    if (onArchive != null)
                      PopupMenuItem(
                        value: 'archive',
                        child: Text(archived ? AnnaStrings.of(context).d3('restoreArchive') : AnnaStrings.of(context).d3('archive')),
                      ),
                    if (onPeople != null)
                      PopupMenuItem(
                        value: 'people',
                        child: Text(AnnaStrings.of(context).d3('linkPeople')),
                      ),
                    if (onPlaces != null)
                      PopupMenuItem(
                        value: 'places',
                        child: Text(AnnaStrings.of(context).d3('places')),
                      ),
                    if (onConnections != null)
                      PopupMenuItem(
                        value: 'connections',
                        child: Text(AnnaStrings.of(context).d3('linkMemories')),
                      ),
                    if (onCopyToNotes != null)
                      PopupMenuItem(
                        value: 'notes',
                        child: Text(AnnaStrings.of(context).copyForNotes),
                      ),
                    if (onCopyToLifeBridge != null)
                      PopupMenuItem(
                        value: 'life_bridge',
                        child: Text(
                          AnnaStrings.of(context).lifeBridgeCopyPayload,
                        ),
                      ),
                    if (onSendToWonderlog != null)
                      PopupMenuItem(
                        value: 'wonderlog',
                        child: Text(
                          AnnaStrings.of(context).ecosystemSendWonderlog,
                        ),
                      ),
                    if (onDelete != null)
                      PopupMenuItem(
                        value: 'delete',
                        child: Text(AnnaStrings.of(context).delete),
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (footer != null) ...[
            const Divider(height: 1),
            footer!,
          ],
        ],
      ),
    );
  }
}

class DiaryZoomableImage extends StatelessWidget {
  final Uint8List? bytes;
  final bool loading;

  const DiaryZoomableImage({
    super.key,
    required this.bytes,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final data = bytes;
    if (data == null || data.isEmpty) {
      return const Center(
        child: Icon(
          Icons.broken_image_outlined,
          color: Colors.white70,
          size: 64,
        ),
      );
    }
    return InteractiveViewer(
      minScale: 0.75,
      maxScale: 6,
      child: Center(
        child: Image.memory(
          data,
          fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => const Icon(
            Icons.broken_image_outlined,
            color: Colors.white70,
            size: 64,
          ),
        ),
      ),
    );
  }
}

class DiaryPhotoViewerShell extends StatelessWidget {
  final String title;
  final Widget image;
  final String caption;
  final List<Widget> metadata;
  final List<Widget> actions;
  final List<Widget> appBarActions;

  const DiaryPhotoViewerShell({
    super.key,
    required this.title,
    required this.image,
    this.caption = '',
    this.metadata = const [],
    this.actions = const [],
    this.appBarActions = const [],
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: appBarActions,
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(child: image),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
              decoration: const BoxDecoration(
                color: Colors.black,
                border: Border(
                  top: BorderSide(color: Colors.white12),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (caption.trim().isNotEmpty) ...[
                    Text(
                      caption.trim(),
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        height: 1.3,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  for (var i = 0; i < metadata.length; i++) ...[
                    metadata[i],
                    if (i < metadata.length - 1) const SizedBox(height: 4),
                  ],
                  if (actions.isNotEmpty) ...[
                    if (metadata.isNotEmpty || caption.trim().isNotEmpty)
                      const SizedBox(height: 12),
                    Row(
                      children: [
                        for (var i = 0; i < actions.length; i++) ...[
                          Expanded(child: actions[i]),
                          if (i < actions.length - 1)
                            const SizedBox(width: 8),
                        ],
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class DiaryMemoryCard extends StatefulWidget {
  final AgendaStore store;
  final DateTime date;

  const DiaryMemoryCard({
    super.key,
    required this.store,
    required this.date,
  });

  @override
  State<DiaryMemoryCard> createState() => _DiaryMemoryCardState();
}

class _DiaryMemoryCardState extends State<DiaryMemoryCard> {
  bool photoBusy = false;
  bool voiceBusy = false;
  bool templateBusy = false;

  List<DiaryBlock> get _blocks {
    final result = widget.store
        .journal(widget.date)
        .blocks
        .where((block) => !block.archived)
        .toList();
    result.sort((a, b) {
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      return b.createdAt.compareTo(a.createdAt);
    });
    return result;
  }

  Future<void> _saveBlocks(List<DiaryBlock> blocks) async {
    final current = widget.store.journal(widget.date);
    await widget.store.saveJournal(
      widget.date,
      current.copyWith(blocks: blocks),
    );
  }

  bool _isDiaryMediaEditCurrent(
    AgendaStore store,
    DateTime date,
    Cap0160TagEditGuard guard,
  ) =>
      mounted && identical(widget.store, store) && widget.date == date &&
      guard.isCurrent;

  Future<void> _applyTemplate() async {
    if (templateBusy) return;
    setState(() => templateBusy = true);
    try {
      final preset = await showDiaryTemplatePicker(context);
      if (preset == null || !mounted) return;

      // A template is a draft until the user explicitly saves the editor.
      // Static prompt bullets must not be presented as tappable checkboxes.
      var editedText = await showDiaryNoteEditor(
        context,
        initialText: preset.seedText.replaceAll('☐', '•'),
      );
      // Keep the submitted draft available after a failed local write.
      // Reopen the editor with the user's exact text so they can retry or
      // explicitly cancel; never silently discard a failed template save.
      while (editedText != null && editedText.trim().isNotEmpty && mounted) {
        try {
          await widget.store.applyDiaryTemplate(
            widget.date,
            preset,
            textOverride: editedText.trim(),
          );
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                AnnaStrings.of(context).d3Format(
                  'templateAdded',
                  {'title': preset.title},
                ),
              ),
            ),
          );
          return;
        } catch (_) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(AnnaStrings.of(context).d3('templateSaveFailed')),
            ),
          );
          editedText = await showDiaryNoteEditor(
            context,
            initialText: editedText,
          );
        }
      }
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AnnaStrings.of(context).d3('templateSaveFailed')),
        ),
      );
    } finally {
      if (mounted) setState(() => templateBusy = false);
    }
  }

  Future<void> _addNote([DiaryBlock? existing]) async {
    final value = await showDiaryNoteEditor(
      context,
      initialText: existing?.text ?? '',
      editing: existing != null,
    );
    if (value == null || value.isEmpty) return;

    final blocks = [...widget.store.journal(widget.date).blocks];
    if (existing == null) {
      blocks.add(
        DiaryBlock(
          id: const Uuid().v4(),
          type: DiaryBlockType.note,
          createdAt: DateTime.now(),
          text: value,
        ),
      );
    } else {
      final index = blocks.indexWhere((block) => block.id == existing.id);
      if (index >= 0) blocks[index] = existing.copyWith(text: value);
    }
    await _saveBlocks(blocks);
  }

  Future<void> _addPhoto() async {
    if (photoBusy) return;
    final store = widget.store;
    final date = widget.date;
    final guard = Cap0160TagEditGuard(store);
    bool current() => _isDiaryMediaEditCurrent(store, date, guard);
    if (!current()) return;
    final source = await _chooseDiaryImageSource(context);
    if (source == null || !mounted || !current() || photoBusy) return;

    setState(() => photoBusy = true);
    try {
      final imageBytes = await _pickCompressedDiaryImageBytes(source);
      if (imageBytes == null || !mounted || !current()) return;
      final caption = await showDiaryCaptionEditor(context, adding: true);
      if (caption == null || !current()) return;

      final thumbnailBytes = await _diaryThumbnailBytes(imageBytes);
      if (!current()) return;
      await store.withDiaryMediaTransaction((put) async {
        if (!current()) return;
        final mediaAssetId = await put(imageBytes);
        if (!current()) return;
        final mediaThumbnailAssetId = await put(thumbnailBytes);
        if (!current()) return;
        final journal = store.journal(date);
        final blocks = [
          ...journal.blocks,
          DiaryBlock(
            id: const Uuid().v4(),
            type: DiaryBlockType.photo,
            createdAt: DateTime.now(),
            text: caption,
            mediaAssetId: mediaAssetId,
            mediaThumbnailAssetId: mediaThumbnailAssetId,
          ),
        ];
        await store.saveJournal(
          date,
          journal.copyWith(blocks: blocks),
          scopeGuard: guard,
        );
      });
    } on Cap0160ScopeChanged {
      return;
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AnnaStrings.of(context).d3('cannotAddPhoto')),
        ),
      );
    } finally {
      if (mounted) setState(() => photoBusy = false);
    }
  }

  Future<void> _addVoice() async {
    if (voiceBusy) return;
    final store = widget.store;
    final date = widget.date;
    final guard = Cap0160TagEditGuard(store);
    bool current() => _isDiaryMediaEditCurrent(store, date, guard);
    if (!current()) return;
    setState(() => voiceBusy = true);
    try {
      final capture = await _captureVoiceClip(context);
      if (capture == null || !mounted || !current()) return;
      final caption = await showDiaryCaptionEditor(context, adding: true);
      if (caption == null || !current()) return;

      await store.withDiaryMediaTransaction((put) async {
        if (!current()) return;
        final mediaAssetId = await put(capture.bytes);
        if (!current()) return;
        final journal = store.journal(date);
        final blocks = [
          ...journal.blocks,
          DiaryBlock(
            id: const Uuid().v4(),
            type: DiaryBlockType.voice,
            createdAt: DateTime.now(),
            text: caption,
            mediaAssetId: mediaAssetId,
            audioDurationMs: capture.durationMs,
            audioMimeType: capture.mimeType,
          ),
        ];
        await store.saveJournal(
          date,
          journal.copyWith(blocks: blocks),
          scopeGuard: guard,
        );
      });
    } on Cap0160ScopeChanged {
      return;
    } finally {
      if (mounted) setState(() => voiceBusy = false);
    }
  }

  Future<void> _editVoiceCaption(DiaryBlock block) async {
    final value = await showDiaryCaptionEditor(
      context,
      initialText: block.text,
    );
    if (value == null) return;

    final blocks = [...widget.store.journal(widget.date).blocks];
    final index = blocks.indexWhere((candidate) => candidate.id == block.id);
    if (index >= 0) {
      blocks[index] = block.copyWith(text: value);
      await _saveBlocks(blocks);
    }
  }

  Future<void> _playVoice(DiaryBlock block) async {
    if (!block.hasVoiceMedia) return;
    final bytes = await _readDiaryMediaBytes(
      assetId: block.mediaAssetId,
      fallbackBase64: block.audioBase64,
    );
    if (bytes == null || bytes.isEmpty || !mounted) return;

    if (kIsWeb) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            AnnaStrings.of(context).d3('webAudioHint'),
          ),
        ),
      );
      return;
    }

    try {
      await VoiceDiaryService.instance.play(bytes);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AnnaStrings.of(context).d3('cannotPlayAudio'))),
        );
      }
    }
  }

  Future<void> _editPhotoCaption(DiaryBlock block) async {
    final value = await showDiaryCaptionEditor(
      context,
      initialText: block.text,
    );
    if (value == null) return;

    final blocks = [...widget.store.journal(widget.date).blocks];
    final index = blocks.indexWhere((candidate) => candidate.id == block.id);
    if (index >= 0) {
      blocks[index] = block.copyWith(text: value);
      await _saveBlocks(blocks);
    }
  }

  Future<void> _replacePhoto(DiaryBlock block) async {
    if (photoBusy) return;
    final store = widget.store;
    final date = widget.date;
    final guard = Cap0160TagEditGuard(store);
    bool current() => _isDiaryMediaEditCurrent(store, date, guard);
    bool samePhoto(DiaryBlock candidate) =>
        candidate.id == block.id &&
        candidate.type == DiaryBlockType.photo &&
        candidate.mediaAssetId == block.mediaAssetId &&
        candidate.mediaThumbnailAssetId == block.mediaThumbnailAssetId &&
        candidate.imageBase64 == block.imageBase64;
    if (!current()) return;
    final source = await _chooseDiaryImageSource(context);
    if (source == null || !mounted || !current() || photoBusy) return;

    setState(() => photoBusy = true);
    try {
      final imageBytes = await _pickCompressedDiaryImageBytes(source);
      if (imageBytes == null || !current()) return;

      final thumbnailBytes = await _diaryThumbnailBytes(imageBytes);
      if (!current()) return;
      await store.withDiaryMediaTransaction((put) async {
        if (!current() || !store.journal(date).blocks.any(samePhoto)) return;
        final mediaAssetId = await put(imageBytes);
        if (!current()) return;
        final mediaThumbnailAssetId = await put(thumbnailBytes);
        if (!current()) return;
        final journal = store.journal(date);
        final blocks = [...journal.blocks];
        final index = blocks.indexWhere(samePhoto);
        if (index >= 0) {
          blocks[index] = blocks[index].copyWith(
            // The new image must not inherit the previous image description.
            altText: '',
            imageBase64: '',
            mediaAssetId: mediaAssetId,
            mediaThumbnailAssetId: mediaThumbnailAssetId,
            ocrText: '',
            ocrScanned: false,
          );
          await store.saveJournal(
            date,
            journal.copyWith(blocks: blocks),
            scopeGuard: guard,
          );
        }
      });
    } on Cap0160ScopeChanged {
      return;
    } finally {
      if (mounted) setState(() => photoBusy = false);
    }
  }

  Future<void> _openVisionBoard() async {
    final guard = Cap0160TagEditGuard(widget.store);
    if (!guard.isCurrent || !mounted) return;
    final preset = await showVisionBoardPresetPicker(context);
    if (preset == null || !mounted || !guard.isCurrent) return;

    final draft = VisionBoardFoundation.draft(
      preset, createdAt: DateTime.now(),
    );
    await Navigator.push<List<DiarySketchPage>>(
      context,
      MaterialPageRoute(
        builder: (_) => DiarySketchbookScreen(
          initialPages: draft.pages,
          visionBoardMode: true,
          onDraftMediaReleased: () {
            if (guard.isCurrent) {
              widget.store._scheduleMediaMaintenance(
                delay: const Duration(seconds: 12),
              );
            }
          },
          onSavePages: (pages) => VisionBoardFoundation.saveDraft(
            widget.store, widget.date, draft.copyWith(pages: pages),
            scopeGuard: guard,
          ),
        ),
      ),
    );
  }

  Future<void> _openSketch([DiaryBlock? existing]) async {
    final store = widget.store;
    final date = widget.date;
    final guard = Cap0160TagEditGuard(store);
    bool current() => _isDiaryMediaEditCurrent(store, date, guard);
    if (!current()) return;
    final board = existing?.isPersonalVisionBoard == true;
    final initialPages = existing?.pages.isNotEmpty == true
        ? existing!.pages
        : [DiarySketchPage(id: const Uuid().v4())];

    await Navigator.push<List<DiarySketchPage>>(
      context,
      MaterialPageRoute(
        builder: (_) => DiarySketchbookScreen(
          initialPages: initialPages,
          visionBoardMode: board,
          onDraftMediaReleased: () {
            if (guard.isCurrent) {
              store._scheduleMediaMaintenance(
                delay: const Duration(seconds: 12),
              );
            }
          },
          onSavePages: (updated) async {
            if (!current() || updated.isEmpty) return false;
            if (board) {
              return saveExistingPrivateVisionBoard(
                store, date, existing!, updated, scopeGuard: guard,
              );
            }
            // Commit inside the editor's existing shared lease, before pop.
            // Missing draft media must not create an apparently valid sketch.
            for (final page in updated) {
              for (final image in page.imageElements) {
                if (image.mediaAssetId.isNotEmpty) {
                  if (await MediaAssetStore.instance.read(image.mediaAssetId) ==
                      null) {
                    return false;
                  }
                } else if (image.imageBase64.isNotEmpty) {
                  try {
                    base64Decode(image.imageBase64);
                  } catch (_) {
                    return false;
                  }
                } else {
                  return false;
                }
                if (!current()) return false;
              }
            }
            if (!current()) return false;
            final journal = store.journal(date);
            final blocks = [...journal.blocks];
            if (existing == null) {
              blocks.add(DiaryBlock(
                id: const Uuid().v4(),
                type: DiaryBlockType.sketch,
                createdAt: DateTime.now(),
                pages: updated,
              ));
            } else {
              final index = blocks.indexWhere((block) => block.id == existing.id);
              if (index < 0 || !identical(blocks[index], existing)) return false;
              blocks[index] = existing.copyWith(pages: updated);
            }
            try {
              await store.saveJournal(
                date, journal.copyWith(blocks: blocks), scopeGuard: guard,
              );
              return current();
            } on Cap0160ScopeChanged {
              return false;
            }
          },
        ),
      ),
    );
  }

  Future<void> _editPeople(DiaryBlock block) async {
    final selected = await showPeoplePicker(
      context,
      widget.store,
      initialIds: block.personIds,
    );
    if (selected == null) return;
    await widget.store.tagDiaryBlockPeople(widget.date, block.id, selected);
  }

  Future<void> _editPlaces(DiaryBlock block) async {
    final selected = await showDiaryPlacesEditor(
      context,
      initialPlaces: block.places,
      suggestions: widget.store.diaryPlaceNames,
    );
    if (selected == null) return;
    await widget.store.setDiaryBlockPlaces(
      widget.date,
      block.id,
      selected,
    );
  }

  Widget? _metadataFooter(DiaryBlock block) {
    final linked = widget.store.peopleForIds(block.personIds);
    final outgoing = widget.store.relatedDiaryBlocks(block);
    final backlinks = widget.store.backlinksForDiaryBlock(block.id);
    final proposals = Cap0160TagSuggester.forDiary(
      widget.store, widget.date, block, AnnaStrings.of(context).languageCode,
      inlineFastPath: true,
    );
    final hasMetadata = linked.isNotEmpty ||
        block.tags.isNotEmpty ||
        block.places.isNotEmpty ||
        outgoing.isNotEmpty ||
        backlinks.isNotEmpty;
    if (!hasMetadata && proposals.isEmpty) return null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (hasMetadata)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
          ...block.tags.map(
            (tag) => Chip(
              visualDensity: VisualDensity.compact,
              avatar: const Icon(Icons.tag, size: 15),
              label: Text(tag),
            ),
          ),
          ...block.places.map(
            (place) => Chip(
              visualDensity: VisualDensity.compact,
              avatar: const Icon(Icons.place_outlined, size: 16),
              label: Text(place.name),
            ),
          ),
          ...linked.map(
            (person) => Chip(
              visualDensity: VisualDensity.compact,
              avatar: Icon(
                person.favorite ? Icons.star : Icons.person_outline,
                size: 16,
              ),
              label: Text(person.name),
            ),
          ),
          if (outgoing.isNotEmpty)
            Chip(
              visualDensity: VisualDensity.compact,
              avatar: const Icon(Icons.link_outlined, size: 16),
              label: Text(AnnaStrings.of(context).d3LinkedCount(outgoing.length)),
            ),
          if (backlinks.isNotEmpty)
            Chip(
              visualDensity: VisualDensity.compact,
              avatar: const Icon(Icons.link, size: 16),
              label: Text(AnnaStrings.of(context).d3BacklinksCount(backlinks.length)),
            ),
              ],
            ),
          if (proposals.isNotEmpty) ...[
            if (hasMetadata) const SizedBox(height: 8),
            Cap0160InlineTagSuggestions(
              proposals: proposals,
              languageCode: AnnaStrings.of(context).languageCode,
              onSelected: (tag) =>
                  _editTags(block, preselectedTag: tag),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _editConnections(DiaryBlock block) async {
    final selected = await showDiaryConnectionsPicker(
      context,
      widget.store,
      source: block,
    );
    if (selected == null) return;
    await widget.store.setDiaryBlockConnections(
      widget.date,
      block.id,
      selected,
    );
  }

  Future<void> _editTags(DiaryBlock block, {String? preselectedTag}) async {
    final guard = Cap0160TagEditGuard(widget.store);
    if (!guard.isCurrent) return;
    final proposals = Cap0160TagSuggester.forDiary(
      widget.store, widget.date, block,
      AnnaStrings.of(context).languageCode,
    );
    if (preselectedTag != null &&
        !Cap0160TagSuggester.forDiary(
          widget.store, widget.date, block,
          AnnaStrings.of(context).languageCode,
          inlineFastPath: true,
        ).any((item) => item.tag == preselectedTag)) {
      return;
    }
    final draftTags = preselectedTag == null
        ? block.tags
        : normalizeOrganizationTags([...block.tags, preselectedTag]);
    final tags = await showOrganizationTagsEditor(
      context,
      initialTags: draftTags,
      suggestions: normalizeOrganizationTags(
        widget.store.journals.values
            .expand((journal) => journal.blocks)
            .where((record) => !record.archived)
            .expand((record) => record.tags),
      ),
      offlineProposals: proposals,
    );
    if (tags == null || !guard.isCurrent ||
        !widget.store.journal(widget.date).blocks.any(
          (current) => current.id == block.id && !current.archived &&
              current.text == block.text &&
              listEquals(current.tags, block.tags),
        )) {
      return;
    }
    try {
      await widget.store.setDiaryTags(widget.date, block.id, tags,
          scopeGuard: guard);
    } on Cap0160ScopeChanged {
      // Profile transition invalidated this edit; no data was committed.
      return;
    }
  }

  Future<void> _togglePinned(DiaryBlock block) =>
      widget.store.toggleDiaryPinned(widget.date, block.id);

  Future<void> _toggleArchived(DiaryBlock block) =>
      widget.store.toggleDiaryArchived(widget.date, block.id);

  Future<void> _copyToNotes(DiaryBlock block) async {
    final text = widget.store.notesBridgeTextForDiary(
      widget.date,
      block,
      strings: AnnaStrings.of(context),
    );
    await copyNotesBridgePayload(context, text);
  }

  Future<void> _copyToLifeBridge(DiaryBlock block) async {
    final payload = widget.store.exportLifeBridgeDiaryBlock(block);
    await copyLifeBridgePayload(context, payload);
  }


  Future<void> _sendToWonderlog(DiaryBlock block) async {
    final package = widget.store.exportEcosystemDiaryBlock(
      block,
      targetApp: EcosystemAppId.wonderlog,
    );
    await sendEcosystemTransferPackage(context, package);
  }

  Future<void> _delete(DiaryBlock block) async {
    final confirmed = await confirmDiaryContentDelete(
      context,
      movesToTrash: true,
    );
    if (!confirmed) return;

    await widget.store.moveDiaryBlockToTrash(widget.date, block.id);
  }

  void _openPhoto(DiaryBlock block) {
    if (!block.hasPhotoMedia) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => DiaryPhotoViewerScreen(
          store: widget.store,
          date: widget.date,
          block: block,
        ),
      ),
    );
  }

  Widget _blockCard(BuildContext context, DiaryBlock block) {
    final time = DateFormat('HH:mm', AnnaStrings.intlLocale(context)).format(block.createdAt);

    switch (block.type) {
      case DiaryBlockType.note:
        return DiaryContentCard(
          kind: DiaryContentKind.note,
          title: block.text,
          subtitle: AnnaStrings.of(context).d3Format('noteTimed', {'time': time}),
          onOpen: () => _addNote(block),
          onEdit: () => _addNote(block),
          onPeople: () => _editPeople(block),
          onPlaces: () => _editPlaces(block),
          onConnections: () => _editConnections(block),
          onPin: () => _togglePinned(block),
          onArchive: () => _toggleArchived(block),
          onTags: () => _editTags(block),
          onCopyToNotes: () => _copyToNotes(block),
          onCopyToLifeBridge: () => _copyToLifeBridge(block),
          onSendToWonderlog:
              block.type == DiaryBlockType.note || block.type == DiaryBlockType.photo
                  ? () => _sendToWonderlog(block)
                  : null,
          pinned: block.pinned,
          archived: block.archived,
          footer: _metadataFooter(block),
          onDelete: () => _delete(block),
        );
      case DiaryBlockType.photo:
        return DiaryContentCard(
          kind: DiaryContentKind.photo,
          title: block.text.trim().isEmpty
              ? AnnaStrings.of(context).d3('photoOfDay')
              : block.text,
          subtitle: AnnaStrings.of(context).d3Format('photoTimed', {'time': time}),
          preview: !block.hasPhotoMedia
              ? null
              : DiaryMediaImage(
                  assetId: block.mediaThumbnailAssetId.isNotEmpty
                      ? block.mediaThumbnailAssetId
                      : block.mediaAssetId,
                  fallbackBase64: block.imageBase64,
                  fit: BoxFit.cover,
                  cacheWidth: 720,
                ),
          onOpen: () => _openPhoto(block),
          onEditCaption: () => _editPhotoCaption(block),
          onReplacePhoto: () => _replacePhoto(block),
          onPeople: () => _editPeople(block),
          onPlaces: () => _editPlaces(block),
          onConnections: () => _editConnections(block),
          onPin: () => _togglePinned(block),
          onArchive: () => _toggleArchived(block),
          onTags: () => _editTags(block),
          onCopyToNotes: () => _copyToNotes(block),
          onCopyToLifeBridge: () => _copyToLifeBridge(block),
          onSendToWonderlog:
              block.type == DiaryBlockType.note || block.type == DiaryBlockType.photo
                  ? () => _sendToWonderlog(block)
                  : null,
          pinned: block.pinned,
          archived: block.archived,
          footer: _metadataFooter(block),
          onDelete: () => _delete(block),
        );
      case DiaryBlockType.sketch:
        final page = block.pages.isEmpty
            ? DiarySketchPage(id: block.id)
            : block.pages.first;
        return DiaryContentCard(
          kind: DiaryContentKind.sketch,
          title: block.isPersonalVisionBoard
              ? (block.text.trim().isEmpty
                  ? VisionBoardUiCopy.add(AnnaStrings.of(context))
                  : block.text)
              : (block.pages.length <= 1
                  ? AnnaStrings.of(context).v100Sketch
                  : AnnaStrings.of(context).d3SketchPages(block.pages.length)),
          subtitle: AnnaStrings.of(context).d3SketchTimed(time),
          preview: DiarySketchPagePreview(
            page: page, freeformFit: block.isPersonalVisionBoard,
          ),
          onOpen: () => _openSketch(block),
          onEdit: () => _openSketch(block),
          onPeople: () => _editPeople(block),
          onPlaces: () => _editPlaces(block),
          onConnections: () => _editConnections(block),
          onPin: () => _togglePinned(block),
          onArchive: () => _toggleArchived(block),
          onTags: () => _editTags(block),
          onCopyToNotes: () => _copyToNotes(block),
          onCopyToLifeBridge: () => _copyToLifeBridge(block),
          onSendToWonderlog:
              block.type == DiaryBlockType.note || block.type == DiaryBlockType.photo
                  ? () => _sendToWonderlog(block)
                  : null,
          pinned: block.pinned,
          archived: block.archived,
          footer: _metadataFooter(block),
          onDelete: () => _delete(block),
        );
      case DiaryBlockType.voice:
        final duration = block.audioDurationMs <= 0
            ? ''
            : ' · ${_formatVoiceDuration(block.audioDurationMs)}';
        return DiaryContentCard(
          kind: DiaryContentKind.voice,
          title: block.text.trim().isEmpty ? AnnaStrings.of(context).d3('voiceNote') : block.text,
          subtitle: AnnaStrings.of(context).d3Format('voiceTimed', {'duration': duration, 'time': time}),
          onOpen: () => _playVoice(block),
          onEdit: () => _editVoiceCaption(block),
          onPeople: () => _editPeople(block),
          onPlaces: () => _editPlaces(block),
          onConnections: () => _editConnections(block),
          onPin: () => _togglePinned(block),
          onArchive: () => _toggleArchived(block),
          onTags: () => _editTags(block),
          onCopyToNotes: () => _copyToNotes(block),
          onCopyToLifeBridge: () => _copyToLifeBridge(block),
          onSendToWonderlog:
              block.type == DiaryBlockType.note || block.type == DiaryBlockType.photo
                  ? () => _sendToWonderlog(block)
                  : null,
          pinned: block.pinned,
          archived: block.archived,
          footer: _metadataFooter(block),
          statusIcon: const Icon(Icons.play_circle_outline),
          onDelete: () => _delete(block),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final blocks = _blocks;

    return DiaryComposerSection(
      title: AnnaStrings.of(context).d3('myDiary'),
      subtitle:
          AnnaStrings.of(context).d3('diaryPrivateSubtitle'),
      memoriesLabel: AnnaStrings.of(context).memories,
      emptyText:
          AnnaStrings.of(context).d3('diaryBuild'),
      onMemories: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => DiaryMemoriesScreen(store: widget.store),
        ),
      ),
      onAddNote: () => _addNote(),
      onAddSketch: () => _openSketch(),
      onAddVisionBoard: _openVisionBoard,
      onAddPhoto: _addPhoto,
      onAddVoice: _addVoice,
      onTemplates: _applyTemplate,
      photoBusy: photoBusy,
      voiceBusy: voiceBusy,
      children: blocks
          .map((block) => _blockCard(context, block))
          .toList(growable: false),
    );
  }
}
enum _DiaryMemoriesView { forYou, timeline, days, months, years }
