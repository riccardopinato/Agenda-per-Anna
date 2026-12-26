part of '../../main.dart';

enum _WorkoutSection { sessions, plans }

class WorkoutScreen extends StatefulWidget {
  final AgendaStore store;

  const WorkoutScreen({
    super.key,
    required this.store,
  });

  @override
  State<WorkoutScreen> createState() => _WorkoutScreenState();
}

class _WorkoutScreenState extends State<WorkoutScreen> {
  _WorkoutSection section = _WorkoutSection.sessions;
  WorkoutSport? sportFilter;

  List<WorkoutSession> get _sessions {
    final all = widget.store.workoutHistory;
    final filter = sportFilter;
    if (filter == null) return all;
    return all.where((session) => session.sport == filter).toList();
  }

  Future<void> _openSessionEditor({
    WorkoutSession? existing,
    WorkoutPlan? plan,
  }) async {
    final result = await showWorkoutSessionEditor(
      context,
      store: widget.store,
      existing: existing,
      plan: plan,
    );
    if (result == null) return;
    await widget.store.saveWorkoutSession(result);
  }

  Future<void> _openPlanEditor({WorkoutPlan? existing}) async {
    final guard = Cap0160TagEditGuard(widget.store);
    if (!guard.isCurrent) return;
    final result = await showWorkoutPlanEditor(
      context,
      store: widget.store,
      existing: existing,
    );
    if (!mounted || result == null || !guard.isCurrent) return;
    try {
      await widget.store.saveWorkoutPlan(result,
          guard: guard, expected: existing);
    } on Cap0160ScopeChanged {
      return;
    } catch (_) {
      if (!mounted || !guard.isCurrent) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(AnnaStrings.of(context).d3('shared_operationFailed')),
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final strings = AnnaStrings.of(context);
    return AnimatedBuilder(
      animation: widget.store.workoutRevision,
      builder: (context, _) => Scaffold(
        appBar: AppBar(
          title: Text(
            strings.workout,
            style: const TextStyle(fontWeight: FontWeight.w900),
          ),
        ),
        floatingActionButton: FloatingActionButton.extended(
          onPressed: section == _WorkoutSection.sessions
              ? () => _openSessionEditor()
              : () => _openPlanEditor(),
          icon: Icon(
            section == _WorkoutSection.sessions
                ? Icons.add_rounded
                : Icons.playlist_add_rounded,
          ),
          label: Text(
            section == _WorkoutSection.sessions
                ? strings.record
                : strings.newWorkoutPlan,
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: SegmentedButton<_WorkoutSection>(
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: _WorkoutSection.sessions,
                      icon: const Icon(Icons.history_rounded),
                      label: Text(strings.workoutSessions),
                    ),
                    ButtonSegment(
                      value: _WorkoutSection.plans,
                      icon: const Icon(Icons.assignment_outlined),
                      label: Text(strings.workoutPlans),
                    ),
                  ],
                  selected: {section},
                  onSelectionChanged: (value) =>
                      setState(() => section = value.first),
                ),
              ),
              if (section == _WorkoutSection.sessions)
                _buildSportFilters(context),
              Expanded(
                child: section == _WorkoutSection.sessions
                    ? _buildSessions()
                    : _buildPlans(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSportFilters(BuildContext context) {
    final used = <WorkoutSport>{
      for (final session in widget.store.workoutSessions) session.sport,
    };
    final sports = WorkoutSport.values
        .where((sport) => used.contains(sport))
        .toList(growable: false);

    return SizedBox(
      height: 48,
      child: ListView(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        scrollDirection: Axis.horizontal,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 3),
            child: FilterChip(
              selected: sportFilter == null,
              label: Text(AnnaStrings.of(context).all),
              onSelected: (_) => setState(() => sportFilter = null),
            ),
          ),
          for (final sport in sports)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3),
              child: FilterChip(
                selected: sportFilter == sport,
                avatar: Icon(sport.icon, size: 17),
                label: Text(AnnaStrings.of(context).workoutSportLabel(sport)),
                onSelected: (_) => setState(() => sportFilter = sport),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSessions() {
    final strings = AnnaStrings.of(context);
    final sessions = _sessions;
    if (sessions.isEmpty) {
      return _WorkoutEmptyState(
        icon: Icons.sports_outlined,
        title: strings.noWorkouts,
        subtitle: strings.noWorkoutsDescription,
      );
    }

    final totalDistance = sessions
        .where((session) => session.distanceKm != null)
        .fold<double>(0, (sum, session) => sum + session.distanceKm!);
    final totalSeconds =
        sessions.fold<int>(0, (sum, session) => sum + session.durationSeconds);

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 96),
      children: [
        _WorkoutSummaryCard(
          sessions: sessions.length,
          totalDistance: totalDistance,
          totalSeconds: totalSeconds,
          store: widget.store,
        ),
        const SizedBox(height: 8),
        for (final session in sessions)
          _WorkoutSessionCard(
            store: widget.store,
            session: session,
            onEdit: () => _openSessionEditor(existing: session),
            onDelete: () async {
              final removed =
                  await widget.store.moveWorkoutSessionToTrash(session.id);
              if (!mounted || !removed) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(strings.workoutMovedToTrash),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildPlans() {
    final strings = AnnaStrings.of(context);
    final plans = widget.store.workoutPlansSorted;
    if (plans.isEmpty) {
      return _WorkoutEmptyState(
        icon: Icons.assignment_outlined,
        title: strings.noWorkoutPlans,
        subtitle: strings.noWorkoutPlansDescription,
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 96),
      children: [
        for (final plan in plans)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        child: Icon(plan.sport.icon),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              plan.name,
                              style: const TextStyle(
                                fontWeight: FontWeight.w900,
                                fontSize: 17,
                              ),
                            ),
                            Text(
                              '${strings.workoutSportLabel(plan.sport)} · ${strings.workoutPlanEntries(plan.exercises.length)}',
                            ),
                          ],
                        ),
                      ),
                      PopupMenuButton<String>(
                        onSelected: (value) async {
                          if (value == 'edit') {
                            await _openPlanEditor(existing: plan);
                          } else if (value == 'delete') {
                            final removed = await widget.store
                                .moveWorkoutPlanToTrash(plan.id);
                            if (!mounted || !removed) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(strings.workoutPlanMovedToTrash),
                              ),
                            );
                          }
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'edit',
                            child: Text(strings.edit),
                          ),
                          PopupMenuItem(
                            value: 'delete',
                            child: Text(strings.delete),
                          ),
                        ],
                      ),
                    ],
                  ),
                  if (plan.note.trim().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(plan.note.trim()),
                  ],
                  if (plan.exercises.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    for (final exercise in plan.exercises.take(5))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '• ${_workoutExerciseLabel(exercise, strings)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    if (plan.exercises.length > 5)
                      Text(
                        strings.moreEntries(plan.exercises.length - 5),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                  ],
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: () => _openSessionEditor(plan: plan),
                    icon: const Icon(Icons.play_arrow_rounded),
                    label: Text(strings.recordFromPlan),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _WorkoutSummaryCard extends StatelessWidget {
  final int sessions;
  final double totalDistance;
  final int totalSeconds;
  final AgendaStore store;

  const _WorkoutSummaryCard({
    required this.sessions,
    required this.totalDistance,
    required this.totalSeconds,
    required this.store,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Wrap(
          spacing: 20,
          runSpacing: 10,
          children: [
            _WorkoutMetric(
              icon: Icons.sports_outlined,
              value: '$sessions',
              label: AnnaStrings.of(context).sessionsMetric,
            ),
            if (totalDistance > 0)
              _WorkoutMetric(
                icon: Icons.route_outlined,
                value: totalDistance.toStringAsFixed(
                  totalDistance % 1 == 0 ? 0 : 1,
                ),
                label: 'km',
              ),
            if (totalSeconds > 0)
              _WorkoutMetric(
                icon: Icons.timer_outlined,
                value: store.formatWorkoutDuration(totalSeconds),
                label: AnnaStrings.of(context).timeMetric,
              ),
          ],
        ),
      ),
    );
  }
}

class _WorkoutMetric extends StatelessWidget {
  final IconData icon;
  final String value;
  final String label;

  const _WorkoutMetric({
    required this.icon,
    required this.value,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 19),
        const SizedBox(width: 6),
        Text(
          value,
          style: const TextStyle(fontWeight: FontWeight.w900),
        ),
        const SizedBox(width: 4),
        Text(label),
      ],
    );
  }
}

class _WorkoutSessionCard extends StatelessWidget {
  final AgendaStore store;
  final WorkoutSession session;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _WorkoutSessionCard({
    required this.store,
    required this.session,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final strings = AnnaStrings.of(context);
    final performance = store.workoutPerformanceLabel(session);
    final facts = <String>[
      DateFormat('d MMM yyyy', AnnaStrings.intlLocale(context)).format(session.date),
      if (session.distanceKm != null)
        '${session.distanceKm!.toStringAsFixed(session.distanceKm! % 1 == 0 ? 0 : 2)} km',
      if (session.durationSeconds > 0)
        store.formatWorkoutDuration(session.durationSeconds),
      if (performance != null) performance,
      if (session.elevationGainM != null) '+${session.elevationGainM} m',
      if (session.effort != null) 'RPE ${session.effort}/10',
    ];

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ListTile(
        leading: CircleAvatar(
          child: Icon(session.sport.icon),
        ),
        title: Text(
          session.title.trim().isEmpty
              ? strings.workoutSportLabel(session.sport)
              : session.title.trim(),
          style: const TextStyle(fontWeight: FontWeight.w900),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('${strings.workoutSportLabel(session.sport)} · ${facts.join(' · ')}'),
            if (session.planName.isNotEmpty)
              Text(strings.workoutPlanPrefix(session.planName)),
            if (session.note.trim().isNotEmpty)
              Text(
                session.note.trim(),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
          ],
        ),
        isThreeLine:
            session.note.trim().isNotEmpty || session.planName.isNotEmpty,
        onTap: onEdit,
        trailing: PopupMenuButton<String>(
          onSelected: (value) {
            if (value == 'edit') onEdit();
            if (value == 'delete') onDelete();
          },
          itemBuilder: (_) => [
            PopupMenuItem(value: 'edit', child: Text(strings.edit)),
            PopupMenuItem(value: 'delete', child: Text(strings.delete)),
          ],
        ),
      ),
    );
  }
}

class _WorkoutEmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String subtitle;

  const _WorkoutEmptyState({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 52),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 19,
                fontWeight: FontWeight.w900,
              ),
            ),
            const SizedBox(height: 7),
            Text(subtitle, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }
}

Future<WorkoutSession?> showWorkoutSessionEditor(
  BuildContext context, {
  required AgendaStore store,
  WorkoutSession? existing,
  WorkoutPlan? plan,
}) async {
  final strings = AnnaStrings.of(context);
  var sport = existing?.sport ?? plan?.sport ?? WorkoutSport.running;
  var date = existing?.date ?? DateTime.now();
  final titleController = TextEditingController(
    text: existing?.title ?? (plan?.name ?? ''),
  );
  final durationController = TextEditingController(
    text: existing != null && existing.durationSeconds > 0
        ? store.formatWorkoutDuration(existing.durationSeconds)
        : '',
  );
  final distanceController = TextEditingController(
    text: existing?.distanceKm?.toString() ?? '',
  );
  final elevationController = TextEditingController(
    text: existing?.elevationGainM?.toString() ?? '',
  );
  final noteController = TextEditingController(text: existing?.note ?? '');
  var effort = existing?.effort;
  String? error;

  int parseDuration(String raw) {
    final value = raw.trim();
    if (value.isEmpty) return 0;
    final parts = value.split(':').map(int.tryParse).toList();
    if (parts.any((part) => part == null)) return -1;
    if (parts.length == 3) {
      return parts[0]! * 3600 + parts[1]! * 60 + parts[2]!;
    }
    if (parts.length == 2) {
      return parts[0]! * 60 + parts[1]!;
    }
    if (parts.length == 1) {
      return parts[0]! * 60;
    }
    return -1;
  }

  final result = await showModalBottomSheet<WorkoutSession>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (context, setLocal) {
        Future<void> pickDate() async {
          final picked = await showDatePicker(
            context: context,
            initialDate: date,
            firstDate: DateTime(2000),
            lastDate: DateTime.now().add(const Duration(days: 365)),
          );
          if (picked != null) setLocal(() => date = picked);
        }

        void save() {
          final seconds = parseDuration(durationController.text);
          if (seconds < 0) {
            setLocal(
              () => error =
                  strings.invalidWorkoutDuration,
            );
            return;
          }
          final distance = double.tryParse(
            distanceController.text.trim().replaceAll(',', '.'),
          );
          final elevation = int.tryParse(elevationController.text.trim());
          if (distanceController.text.trim().isNotEmpty &&
              (distance == null || distance <= 0)) {
            setLocal(() => error = strings.invalidWorkoutDistance);
            return;
          }
          if (elevationController.text.trim().isNotEmpty &&
              (elevation == null || elevation < 0)) {
            setLocal(() => error = strings.invalidWorkoutElevation);
            return;
          }

          final now = DateTime.now();
          Navigator.pop(
            sheetContext,
            WorkoutSession(
              id: existing?.id ?? const Uuid().v4(),
              sport: sport,
              title: titleController.text.trim(),
              date: date,
              durationSeconds: seconds,
              distanceKm: distance,
              elevationGainM: elevation,
              effort: effort,
              note: noteController.text.trim(),
              planName: existing?.planName ?? plan?.name ?? '',
              exercises:
                  existing?.exercises ?? plan?.exercises ?? const [],
              createdAt: existing?.createdAt ?? now,
            ),
          );
        }

        return Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            bottom: MediaQuery.viewInsetsOf(context).bottom + 16,
          ),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    existing == null
                        ? strings.recordWorkout
                        : strings.editWorkout,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w900,
                        ),
                  ),
                  if (plan != null) ...[
                    const SizedBox(height: 5),
                    Text(strings.fromWorkoutPlan(plan.name)),
                  ],
                  const SizedBox(height: 14),
                  DropdownButtonFormField<WorkoutSport>(
                    initialValue: sport,
                    decoration: InputDecoration(
                      labelText: strings.sport,
                      prefixIcon: const Icon(Icons.sports_outlined),
                    ),
                    items: WorkoutSport.values
                        .map(
                          (value) => DropdownMenuItem(
                            value: value,
                            child: Text(strings.workoutSportLabel(value)),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value != null) setLocal(() => sport = value);
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: titleController,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      labelText: strings.optionalTitle,
                      hintText: sport == WorkoutSport.running
                          ? strings.workoutRunningHint
                          : sport == WorkoutSport.cycling
                              ? strings.workoutCyclingHint
                              : strings.workoutGenericHint,
                    ),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: pickDate,
                    icon: const Icon(Icons.calendar_today_outlined),
                    label: Text(
                      DateFormat('EEEE d MMMM yyyy', AnnaStrings.intlLocale(context)).format(date),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: durationController,
                          keyboardType: TextInputType.datetime,
                          decoration: InputDecoration(
                            labelText: strings.duration,
                            hintText: strings.d3('workoutDurationExample'),
                            prefixIcon: const Icon(Icons.timer_outlined),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: distanceController,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: InputDecoration(
                            labelText: strings.distanceKm,
                            hintText: strings.d3('workoutDistanceExample'),
                            prefixIcon: const Icon(Icons.route_outlined),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: elevationController,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: strings.elevationGain,
                            hintText: strings.optional,
                            prefixIcon: const Icon(Icons.terrain_outlined),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: DropdownButtonFormField<int?>(
                          initialValue: effort,
                          decoration: InputDecoration(
                            labelText: strings.intensity,
                            prefixIcon: const Icon(Icons.speed_outlined),
                          ),
                          items: [
                            const DropdownMenuItem<int?>(
                              value: null,
                              child: Text('—'),
                            ),
                            for (var value = 1; value <= 10; value++)
                              DropdownMenuItem<int?>(
                                value: value,
                                child: Text('$value / 10'),
                              ),
                          ],
                          onChanged: (value) =>
                              setLocal(() => effort = value),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteController,
                    minLines: 2,
                    maxLines: 5,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      labelText: strings.notes,
                      hintText: strings.workoutNotesHint,
                      alignLabelWithHint: true,
                    ),
                  ),
                  if ((existing?.exercises ?? plan?.exercises ?? const [])
                      .isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text(
                      strings.planUsed,
                      style: Theme.of(context).textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w900,
                          ),
                    ),
                    const SizedBox(height: 5),
                    for (final exercise
                        in (existing?.exercises ?? plan?.exercises ?? const [])
                            .take(8))
                      Text('• ${_workoutExerciseLabel(exercise, strings)}'),
                  ],
                  if (error != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: save,
                    icon: const Icon(Icons.save_outlined),
                    label: Text(strings.saveWorkout),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );

  titleController.dispose();
  durationController.dispose();
  distanceController.dispose();
  elevationController.dispose();
  noteController.dispose();
  return result;
}

Future<WorkoutPlan?> showWorkoutPlanEditor(
  BuildContext context, {
  required AgendaStore store,
  WorkoutPlan? existing,
}) async {
  final strings = AnnaStrings.of(context);
  var sport = existing?.sport ?? WorkoutSport.gym;
  final nameController = TextEditingController(text: existing?.name ?? '');
  final noteController = TextEditingController(text: existing?.note ?? '');
  final initialExercisesText = existing?.exercises
          .map((exercise) => _workoutExerciseLabel(exercise, strings))
          .join('\n') ??
      '';
  final exercisesController = TextEditingController(text: initialExercisesText);
  String? error;

  ModalRoute<WorkoutPlan>? sheetRoute;
  Future<WorkoutPlan?> openSheet() => showModalBottomSheet<WorkoutPlan>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (context, setLocal) {
        sheetRoute ??= ModalRoute.of<WorkoutPlan>(sheetContext);
        bool canEditSheet() =>
            sheetContext.mounted && context.mounted &&
            sheetRoute?.isActive == true && sheetRoute?.isCurrent == true;

        Future<void> importTextFile() async {
          if (!canEditSheet()) return;
          final file = await FilePicker.pickFile(
            type: FileType.custom,
            allowedExtensions: const ['txt', 'csv'],
          );
          if (!canEditSheet() || file == null) return;
          Uint8List bytes;
          try {
            bytes = await file.readAsBytes();
          } catch (_) {
            if (!canEditSheet()) return;
            setLocal(
              () => error = strings.cannotReadFile,
            );
            return;
          }
          if (!canEditSheet()) return;
          if (bytes.isEmpty) {
            setLocal(
              () => error = strings.cannotReadFile,
            );
            return;
          }
          if (bytes.lengthInBytes > 1024 * 1024) {
            setLocal(
              () => error = strings.workoutPlanFileTooLarge,
            );
            return;
          }
          final text = utf8.decode(bytes, allowMalformed: true).trim();
          if (text.isEmpty) {
            setLocal(() => error = strings.fileContainsNoText);
            return;
          }
          exercisesController.text = text;
          setLocal(() => error = null);
        }

        void save() {
          if (!canEditSheet()) return;
          final name = nameController.text.trim();
          if (name.isEmpty) {
            setLocal(() => error = strings.givePlanName);
            return;
          }
          // Display labels are localized and lossy (for example load
          // precision and notes). Preserve original rows without reparsing.
          final List<WorkoutExercise> exercises;
          if (existing != null &&
              exercisesController.text == initialExercisesText) {
            exercises = existing.exercises;
          } else if (existing != null) {
            final remaining = <String, List<WorkoutExercise>>{};
            for (final exercise in existing.exercises) {
              final label = _workoutExerciseLabel(exercise, strings).trim();
              if (label.contains('\n') || label.contains('\r')) {
                // A multiline label cannot be matched safely as individual
                // input rows. Keep the editor open rather than lose data.
                setLocal(() => error = strings.freeTextWorkoutPlanHelp);
                return;
              }
              (remaining[label] ??= <WorkoutExercise>[]).add(exercise);
            }
            final edited = <WorkoutExercise>[];
            for (final sourceLine in
                const LineSplitter().convert(exercisesController.text)) {
              final line = sourceLine.trim();
              if (line.isEmpty) continue;
              final matches = remaining[line];
              if (matches != null && matches.isNotEmpty) {
                edited.add(matches.removeAt(0));
              } else {
                // A modified presentation label is not an import format.
                // Ask for the documented plain/structured exercise syntax
                // instead of silently flattening it into a name.
                if (line.contains(' · ')) {
                  setLocal(() => error = strings.freeTextWorkoutPlanHelp);
                  return;
                }
                edited.addAll(store.parseWorkoutPlanText(line));
              }
              if (edited.length > 80) {
                setLocal(() => error = strings.freeTextWorkoutPlanHelp);
                return;
              }
            }
            exercises = edited;
          } else {
            exercises = store.parseWorkoutPlanText(exercisesController.text);
          }
          final now = DateTime.now();
          Navigator.pop(
            sheetContext,
            WorkoutPlan(
              id: existing?.id ?? const Uuid().v4(),
              name: name,
              sport: sport,
              note: noteController.text.trim(),
              exercises: exercises,
              createdAt: existing?.createdAt ?? now,
              updatedAt: now,
            ),
          );
        }

        return Padding(
          padding: EdgeInsets.only(
            left: 16,
            right: 16,
            bottom: MediaQuery.viewInsetsOf(context).bottom + 16,
          ),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    existing == null ? strings.newWorkoutPlan : strings.editWorkoutPlan,
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w900,
                        ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: nameController,
                    textCapitalization: TextCapitalization.sentences,
                    decoration: InputDecoration(
                      labelText: strings.workoutPlanName,
                      hintText: strings.workoutPlanNameHint,
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<WorkoutSport>(
                    initialValue: sport,
                    decoration: InputDecoration(
                      labelText: strings.sport,
                      prefixIcon: const Icon(Icons.sports_outlined),
                    ),
                    items: WorkoutSport.values
                        .map(
                          (value) => DropdownMenuItem(
                            value: value,
                            child: Text(strings.workoutSportLabel(value)),
                          ),
                        )
                        .toList(),
                    onChanged: (value) {
                      if (value != null) setLocal(() => sport = value);
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: noteController,
                    minLines: 2,
                    maxLines: 4,
                    decoration: InputDecoration(
                      labelText: strings.generalNotes,
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: exercisesController,
                    minLines: 7,
                    maxLines: 14,
                    decoration: InputDecoration(
                      labelText: strings.planExercises,
                      hintText: strings.planExercisesHint,
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    onPressed: importTextFile,
                    icon: const Icon(Icons.upload_file_outlined),
                    label: Text(strings.importWorkoutPlan),
                  ),
                  Text(
                    strings.freeTextWorkoutPlanHelp,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (error != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: save,
                    icon: const Icon(Icons.save_outlined),
                    label: Text(strings.saveWorkoutPlan),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );

  try {
    return await openSheet();
  } finally {
    // The pop result arrives before the reverse transition disposes the
    // sheet's TextFields. Keep their controllers alive until route teardown.
    await sheetRoute?.completed;
    nameController.dispose();
    noteController.dispose();
    exercisesController.dispose();
  }
}

String _workoutExerciseLabel(WorkoutExercise exercise, AnnaStrings strings) {
  final parts = <String>[exercise.name.trim()];
  if (exercise.sets > 0 && exercise.reps.trim().isNotEmpty) {
    parts.add('${exercise.sets}×${exercise.reps.trim()}');
  } else if (exercise.sets > 0) {
    parts.add(strings.workoutSets(exercise.sets));
  } else if (exercise.reps.trim().isNotEmpty) {
    parts.add(exercise.reps.trim());
  }
  if (exercise.loadKg != null) {
    parts.add(
      '${exercise.loadKg!.toStringAsFixed(exercise.loadKg! % 1 == 0 ? 0 : 1)} kg',
    );
  }
  if (exercise.note.trim().isNotEmpty) parts.add(exercise.note.trim());
  return parts.join(' · ');
}
