part of '../main.dart';

class AgendaStore extends ChangeNotifier {
  static const _itemsKey = 'items_v1';
  static const _journalsKey = 'journals_v1';
  static const _monthsKey = 'months_v1';
  static const _weeksKey = 'weeks_v1';
  static const _habitsKey = 'habits_v1';
  static const _birthdaysKey = 'birthdays_v1';
  static const _peopleKey = 'people_v1';
  static const _snapshotsKey = 'backup_snapshots_v1';
  static const _preferencesKey = 'agenda_preferences_v1';
  static const _inboxKey = 'inbox_v1';
  static const _shoppingKey = 'shopping_v1';
  static const _workoutsKey = 'workouts_v1';
  static const _syncQueueKey = 'cloud_sync_queue_v1';
  static const _syncIndexKey = 'cloud_sync_index_v1';
  static const _syncOwnerKey = 'cloud_sync_owner_v1';
  static const _forceFullSyncKey = 'cloud_force_full_sync_v1';
  static const _accountProfilesKey = 'account_profiles_v1';
  static const _activeAccountKey = 'active_account_v1';
  static const _localEntrySelectedKey = 'local_entry_selected_v1';
  static const _legacyClaimedByKey = 'legacy_claimed_by_v1';
  static const _privacyGuardKey = 'privacy_guard_v1';
  static const _entityDeltaPrefix = 'entity_delta_v2_';
  static const _privateSyncCursorPrefix = 'cloud_private_cursor_v2_';
  static const _sharedSyncCursorPrefix = 'cloud_shared_cursor_v2_';
  static const _sharedMediaDeleteRetryPrefix = 'shared_media_delete_retry_v1_';
  static const _webReminderDeleteRetryPrefix = 'web_reminder_delete_retry_v1_';
  static const _restoreIntentPrefix = 'cloud_restore_intents_v1_';
  static const _backupFormat = 'agenda_per_anna_backup';
  static const _backupBundleFormat = 'agenda_per_anna_backup_bundle';
  static const _backupSchemaVersion = 1;
  static const _backupBundleVersion = 1;
  static const _appVersion = appReleaseVersion;
  static const _AgendaBackupDomain _backupDomain = _AgendaBackupDomain();

  @visibleForTesting
  static String? restoreFailurePhaseForTesting;

  final List<AgendaItem> items = [];
  final Map<String, DayJournal> journals = {};
  final Map<String, MonthlyData> months = {};
  final Map<String, WeekData> weeks = {};
  final List<HabitDefinition> habits = [];
  final List<BirthdayEntry> birthdays = [];
  final List<PersonEntry> people = [];
  final List<LocalBackupSnapshot> localSnapshots = [];
  final List<InboxEntry> inbox = [];
  final List<ShoppingItem> shoppingItems = [];
  final List<WorkoutSession> workoutSessions = [];
  final List<WorkoutPlan> workoutPlans = [];
  final List<TrashEntry> trash = [];
  final Map<String, CloudSyncOperation> _syncQueue = {};
  final Map<String, String> _syncIndex = {};
  // One canonical local write queue prevents concurrent sync-index rollbacks
  // from discarding operations committed by another mutation.
  Future<void> _localMutationTail = Future<void>.value();
  // A scoped Gallery can issue two Trash operations in one event turn.
  // Serialize the *whole* optimistic projection and its durable write, not
  // merely the persistence calls, so their rollbacks cannot overlap.
  Future<void> _guardedDiaryTrashTail = Future<void>.value();

  Future<bool> _serializeGuardedDiaryTrash(
    Future<bool> Function() transaction,
  ) async {
    final previous = _guardedDiaryTrashTail;
    final completed = Completer<void>();
    _guardedDiaryTrashTail = completed.future;
    try {
      await previous;
      return await transaction();
    } finally {
      completed.complete();
    }
  }

  final Set<String> _explicitRestoreKeys = <String>{};
  final Map<String, List<AgendaItem>> _dayIndex = {};
  final Map<String, SharedSpace> _sharedAgendaSpaces = {};
  final Map<String, List<SharedEntry>> _sharedAgendaEntriesBySpace = {};
  final Map<String, List<UnifiedAgendaEntry>> _sharedAgendaDayIndex = {};
  final List<UnifiedAgendaEntry> _unifiedAgendaCache = [];
  final Map<String, int> _unifiedMonthCountCache = {};
  final ValueNotifier<int> shellRevision = ValueNotifier<int>(0);
  final ValueNotifier<int> syncRevision = ValueNotifier<int>(0);
  final AgendaStoreSignals signals = AgendaStoreSignals();
  final Map<String, int> _sharedUnreadBySpace = {};
  final Set<String> _unifiedRealtimeSpaceIds = {};
  final Map<String, Timer> _sharedNotificationFallbackTimers = {};
  bool _dayIndexDirty = true;
  bool _unifiedAgendaCacheDirty = true;
  int _pendingUnifiedTaskCountCache = 0;
  AgendaContentFilter agendaContentFilter = AgendaContentFilter.all;
  final Set<String> _unreadableStorageKeys = {};
  AgendaPreferences preferences = const AgendaPreferences();

  /// X10-026: optional, read-only view for the pinned Factory profile kit.
  /// Existing local/Noi/Cloud preference storage, IDs and backups remain
  /// authoritative. Never implicitly enable analytics or sign-in.
  factory_profile.ProfilePreferences get factoryProfileSnapshot {
    final locale = preferences.appLanguage.code;
    final theme = switch (preferences.themeMode) {
      AgendaThemeMode.system => factory_profile.ProfileTheme.system,
      AgendaThemeMode.light => factory_profile.ProfileTheme.light,
      AgendaThemeMode.dark => factory_profile.ProfileTheme.dark,
    };
    return factory_profile.ProfilePreferences(
      displayName: preferences.displayName,
      locale: locale.isEmpty ? 'system' : locale,
      theme: theme,
      analyticsOptIn: false,
    );
  }

  List<HabitDefinition> _starterHabits() {
    final strings = AnnaStrings.forPreference(preferences.appLanguage);
    return [
      HabitDefinition(id: 'water', name: strings.d3StarterHabitWater),
      HabitDefinition(id: 'move', name: strings.d3StarterHabitMove),
      HabitDefinition(id: 'me', name: strings.d3StarterHabitMe),
    ];
  }

  Timer? _cloudSyncTimer;
  Timer? _syncDebounceTimer;
  Timer? _unifiedRealtimeDebounce;
  Timer? _mediaMaintenanceTimer;
  Timer? _deferredCloudSyncTimer;
  final Set<String> _ocrInFlight = <String>{};
  bool _ocrBackfillRunning = false;
  bool _cloudSyncRunning = false;
  bool _sharedFlushRunning = false;
  bool _sharedInteractionFlushRunning = false;
  bool _sharedMediaFlushRunning = false;
  int _sharedConflictCount = 0;
  int _pendingSharedChangeCount = 0;
  int _pendingSharedInteractionCount = 0;
  int _pendingSharedMediaCount = 0;
  DateTime? _lastSharedSyncAt;
  DateTime? _lastSharedSyncAttemptAt;
  String? _lastSharedSyncError;
  String? _activeAccountId;
  // Changes only on actual profile transitions, unlike accountRevision
  // which may also change during unrelated background sync invalidations.
  int _accountScopeEpoch = 0;
  bool _accountScopeTransitioning = false;
  bool _localEntrySelected = false;
  bool _accountScopeResolved = true;

  String? get activeAccountId => _activeAccountId;
  int get accountScopeEpoch => _accountScopeEpoch;
  bool get localEntrySelected => _localEntrySelected;
  bool get accountScopeResolved => _accountScopeResolved;
  bool get entryScopeReady =>
      !_accountScopeTransitioning && _accountScopeResolved &&
      (_activeAccountId != null || _localEntrySelected);
  bool get hasStorageWarnings => _unreadableStorageKeys.isNotEmpty;
  Set<String> get unreadableStorageKeys =>
      Set<String>.unmodifiable(_unreadableStorageKeys);
  int get sharedConflictCount => _sharedConflictCount;
  int get pendingSharedChangeCount => _pendingSharedChangeCount;
  int get pendingSharedInteractionCount => _pendingSharedInteractionCount;
  int get pendingSharedMediaCount => _pendingSharedMediaCount;
  int get totalPendingCloudChanges =>
      pendingCloudChanges +
      _pendingSharedChangeCount +
      _pendingSharedInteractionCount +
      _pendingSharedMediaCount;
  int get totalSharedUnreadCount =>
      _sharedUnreadBySpace.values.fold(0, (sum, count) => sum + count);
  int sharedUnreadCount(String spaceId) => _sharedUnreadBySpace[spaceId] ?? 0;
  DateTime? get lastSharedSyncAt => _lastSharedSyncAt;
  DateTime? get lastSharedSyncAttemptAt => _lastSharedSyncAttemptAt;
  String? get lastSharedSyncError => _lastSharedSyncError;
  bool get hasSharedSyncError => _lastSharedSyncError != null;

  ValueListenable<int> get agendaRevision => signals.agenda;
  ValueListenable<int> get journalRevision => signals.journal;
  ValueListenable<int> get planningRevision => signals.planning;
  ValueListenable<int> get sharedRevision => signals.shared;
  ValueListenable<int> get inboxRevision => signals.inbox;
  ValueListenable<int> get shoppingRevision => signals.shopping;
  ValueListenable<int> get workoutRevision => signals.workout;
  ValueListenable<int> get settingsRevision => signals.settings;
  ValueListenable<int> get backupRevision => signals.backup;
  ValueListenable<int> get lifecycleRevision => signals.lifecycle;
  ValueListenable<int> get accountRevision => signals.account;
  List<SharedSpace> get sharedAgendaSpaces {
    final result = _sharedAgendaSpaces.values.toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));
    return List<SharedSpace>.unmodifiable(result);
  }

  List<SharedEntry> sharedEntriesForSpace(String spaceId) =>
      List<SharedEntry>.unmodifiable(
        _sharedAgendaEntriesBySpace[spaceId] ?? const <SharedEntry>[],
      );

  List<UnifiedAgendaEntry> get unifiedAgendaItems {
    _ensureUnifiedAgendaCache();
    return List<UnifiedAgendaEntry>.unmodifiable(_unifiedAgendaCache);
  }

  int get pendingUnifiedTaskCount {
    _ensureUnifiedAgendaCache();
    return _pendingUnifiedTaskCountCache;
  }

  List<String> get _workingStorageKeys => const [
        _itemsKey,
        _journalsKey,
        _monthsKey,
        _weeksKey,
        _habitsKey,
        _birthdaysKey,
        _peopleKey,
        _snapshotsKey,
        _preferencesKey,
        _inboxKey,
        _shoppingKey,
        _workoutsKey,
        _trashKey,
        _syncQueueKey,
        _syncIndexKey,
        _syncOwnerKey,
        _forceFullSyncKey,
      ];

  Future<LocalStateStore> _localState() async {
    final legacyPreferences = await SharedPreferences.getInstance();
    return LocalStateStore.instance.open(
      legacyPreferences: legacyPreferences,
    );
  }

  String _entityScopeToken([String? accountId]) {
    final scope = accountId == null ? 'guest' : 'user:$accountId';
    return base64UrlEncode(utf8.encode(scope));
  }

  String _entityDeltaScopePrefix([String? accountId]) =>
      '$_entityDeltaPrefix${_entityScopeToken(accountId)}:';

  String _privateSyncCursorKey(String ownerId) =>
      '$_privateSyncCursorPrefix${_entityScopeToken(ownerId)}';

  String _restoreIntentStorageKey(String ownerId) =>
      '$_restoreIntentPrefix${_entityScopeToken(ownerId)}';

  Future<void> _persistExplicitRestoreIntents() async {
    final ownerId = _activeAccountId;
    if (ownerId == null) return;
    final prefs = await _localState();
    final key = _restoreIntentStorageKey(ownerId);
    if (_explicitRestoreKeys.isEmpty) {
      await prefs.remove(key);
    } else {
      await prefs.setString(
        key,
        jsonEncode(_explicitRestoreKeys.toList()..sort()),
      );
    }
  }

  Future<void> _markExplicitRestoreIntent(
    String entityType,
    String entityId,
  ) async {
    if (_activeAccountId == null || entityType.isEmpty || entityId.isEmpty) {
      return;
    }
    _explicitRestoreKeys.add('$entityType:$entityId');
    await _persistExplicitRestoreIntents();
  }

  Future<void> _clearExplicitRestoreIntents(Iterable<String> keys) async {
    var changed = false;
    for (final key in keys) {
      changed = _explicitRestoreKeys.remove(key) || changed;
    }
    if (changed) {
      await _persistExplicitRestoreIntents();
    }
  }

  String _sharedSyncCursorKey(String spaceId) =>
      '$_sharedSyncCursorPrefix${_entityScopeToken(_activeAccountId)}:'
      '${base64UrlEncode(utf8.encode(spaceId))}';

  DateTime? _readSyncCursor(LocalStateStore prefs, String key) =>
      DateTime.tryParse(prefs.getString(key) ?? '')?.toUtc();

  DateTime _nextSyncCursor(
    DateTime? current,
    Iterable<DateTime> revisions,
  ) {
    var next = current;
    for (final revision in revisions) {
      final value = revision.toUtc();
      if (next == null || value.isAfter(next)) next = value;
    }
    return next ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  }

  String _entityDeltaKey(String type, String id) =>
      '${_entityDeltaScopePrefix(_activeAccountId)}$type:'
      '${base64UrlEncode(utf8.encode(id))}';

  Set<String> _activeEntityDeltaKeys(LocalStateStore prefs) {
    final prefix = _entityDeltaScopePrefix(_activeAccountId);
    return prefs.getKeys().where((key) => key.startsWith(prefix)).toSet();
  }

  void _invalidateUnifiedAgendaCache() {
    _unifiedAgendaCacheDirty = true;
  }

  void _ensureUnifiedAgendaCache() {
    if (!_unifiedAgendaCacheDirty) return;

    final result = <UnifiedAgendaEntry>[];
    if (agendaContentFilter != AgendaContentFilter.sharedOnly) {
      result.addAll(items.map(UnifiedAgendaEntry.private));
    }
    if (agendaContentFilter != AgendaContentFilter.privateOnly) {
      for (final space in _sharedAgendaSpaces.values) {
        for (final entry
            in _sharedAgendaEntriesBySpace[space.id] ?? const <SharedEntry>[]) {
          if (entry.type != SharedEntryType.appointment &&
              entry.type != SharedEntryType.task) {
            continue;
          }
          result.add(UnifiedAgendaEntry.shared(entry, space));
        }
      }
    }

    result.sort((a, b) {
      final byDate = b.date.compareTo(a.date);
      if (byDate != 0) return byDate;
      return _compareUnifiedNewestFirst(a, b);
    });

    _unifiedAgendaCache
      ..clear()
      ..addAll(result);
    _pendingUnifiedTaskCountCache = result
        .where((entry) => entry.type == ItemType.task && !entry.done)
        .length;
    _unifiedMonthCountCache.clear();
    for (final entry in result) {
      final key = '${entry.date.year}-${entry.date.month}';
      _unifiedMonthCountCache[key] =
          (_unifiedMonthCountCache[key] ?? 0) + 1;
    }
    _unifiedAgendaCacheDirty = false;
  }

  void _notifyShellChanged() {
    shellRevision.value = shellRevision.value + 1;
  }

  void _notifySyncChanged() {
    syncRevision.value = syncRevision.value + 1;
  }

  void _notifyAgendaChanged() {
    signals.bumpAgenda();
    notifyListeners();
  }

  void _notifyJournalChanged() {
    signals.bumpJournal();
    notifyListeners();
  }

  void _notifyPlanningChanged() {
    signals.bumpPlanning();
    notifyListeners();
  }

  void _notifyJournalAndPlanningChanged() {
    signals.bumpJournal();
    signals.bumpPlanning();
    notifyListeners();
  }

  void _notifySharedChanged() {
    signals.bumpShared();
    notifyListeners();
  }

  void _notifyAgendaAndSharedChanged() {
    signals.bumpAgenda();
    signals.bumpShared();
    notifyListeners();
  }

  void _notifyInboxChanged() {
    signals.bumpInbox();
    notifyListeners();
  }

  void _notifyShoppingChanged() {
    signals.bumpShopping();
    notifyListeners();
  }

  void _notifyWorkoutChanged() {
    signals.bumpWorkout();
    notifyListeners();
  }

  void _notifySettingsChanged() {
    signals.bumpSettings();
    notifyListeners();
  }

  void _notifyBackupChanged() {
    signals.bumpBackup();
    notifyListeners();
  }

  void _notifyLifecycleChanged() {
    signals.bumpLifecycle();
    notifyListeners();
  }

  void _notifyAllDataChanged() {
    signals.bumpAll();
    notifyListeners();
  }

  void _recordSharedSyncError(Object error) {
    _lastSharedSyncError = error.runtimeType.toString();
    _notifySyncChanged();
  }

  Future<void> _applyEntityDeltas(LocalStateStore prefs) async {
    final prefix = _entityDeltaScopePrefix(_activeAccountId);
    final keys =
        prefs.getKeys().where((key) => key.startsWith(prefix)).toList()
          ..sort();

    for (final key in keys) {
      final raw = prefs.getString(key);
      if (raw == null) continue;

      try {
        final envelope =
            Map<String, dynamic>.from(jsonDecode(raw) as Map);
        final type = envelope['type']?.toString() ?? '';
        final id = envelope['id']?.toString() ?? '';
        final deleted = envelope['deleted'] == true;
        final payload = envelope['payload'];

        if (type.isEmpty || id.isEmpty) continue;

        switch (type) {
          case 'item':
            items.removeWhere((item) => item.id == id);
            if (!deleted && payload is Map) {
              items.add(
                AgendaItem.fromJson(
                  Map<String, dynamic>.from(payload),
                ),
              );
            }
            break;
          case 'journal':
            if (deleted) {
              journals.remove(id);
            } else if (payload is Map) {
              journals[id] = DayJournal.fromJson(
                Map<String, dynamic>.from(payload),
              );
            }
            break;
          case 'month':
            if (deleted) {
              months.remove(id);
            } else if (payload is Map) {
              months[id] = MonthlyData.fromJson(
                Map<String, dynamic>.from(payload),
              );
            }
            break;
          case 'week':
            if (deleted) {
              weeks.remove(id);
            } else if (payload is Map) {
              weeks[id] = WeekData.fromJson(
                Map<String, dynamic>.from(payload),
              );
            }
            break;
          case 'habit':
            habits.removeWhere((habit) => habit.id == id);
            if (!deleted && payload is Map) {
              habits.add(
                HabitDefinition.fromJson(
                  Map<String, dynamic>.from(payload),
                ),
              );
            }
            break;
          case 'birthday':
            birthdays.removeWhere((birthday) => birthday.id == id);
            if (!deleted && payload is Map) {
              birthdays.add(
                BirthdayEntry.fromJson(
                  Map<String, dynamic>.from(payload),
                ),
              );
            }
            break;
          case 'person':
            people.removeWhere((person) => person.id == id);
            if (!deleted && payload is Map) {
              people.add(
                PersonEntry.fromJson(
                  Map<String, dynamic>.from(payload),
                ),
              );
            }
            break;
          case 'inbox':
            inbox.removeWhere((entry) => entry.id == id);
            if (!deleted && payload is Map) {
              inbox.add(
                InboxEntry.fromJson(
                  Map<String, dynamic>.from(payload),
                ),
              );
            }
            break;
          case 'shopping':
            shoppingItems.removeWhere((entry) => entry.id == id);
            if (!deleted && payload is Map) {
              shoppingItems.add(
                ShoppingItem.fromJson(
                  Map<String, dynamic>.from(payload),
                ),
              );
            }
            break;
          case 'workout_session':
            workoutSessions.removeWhere((entry) => entry.id == id);
            if (!deleted && payload is Map) {
              workoutSessions.add(
                WorkoutSession.fromJson(
                  Map<String, dynamic>.from(payload),
                ),
              );
            }
            break;
          case 'workout_plan':
            workoutPlans.removeWhere((entry) => entry.id == id);
            if (!deleted && payload is Map) {
              workoutPlans.add(
                WorkoutPlan.fromJson(
                  Map<String, dynamic>.from(payload),
                ),
              );
            }
            break;
          case 'trash':
            trash.removeWhere((entry) => entry.id == id);
            if (!deleted && payload is Map) {
              trash.add(
                TrashEntry.fromJson(
                  Map<String, dynamic>.from(payload),
                ),
              );
            }
            break;
        }
      } catch (_) {
        // A single bad delta must not hide the aggregate baseline.
      }
    }
  }

  Future<void> _compactActiveEntityDeltas(
    LocalStateStore prefs,
  ) async {
    final deltaKeys = _activeEntityDeltaKeys(prefs);
    if (deltaKeys.isEmpty) return;

    final changes = <String, String?>{
      ..._currentWorkingStateChanges(),
      for (final key in deltaKeys) key: null,
    };
    await prefs.writeBatch(changes);
  }

  Future<void> _persistEntityMutations(
    List<
        ({
          String type,
          String id,
          Map<String, dynamic>? payload,
          bool deleted,
        })> mutations, {
    bool createAutoSnapshot = true,
    Cap0160TagEditGuard? scopeGuard,
    void Function()? onScopeRejected,
    void Function()? onMutationFailed,
  }) async {
    final preceding = _localMutationTail;
    final completed = Completer<void>();
    _localMutationTail = completed.future;
    try {
      await preceding;
      await _persistEntityMutationsSerial(
        mutations,
        createAutoSnapshot: createAutoSnapshot,
        scopeGuard: scopeGuard,
      );
    } on Cap0160ScopeChanged {
      // Revert private UI projections before releasing the mutation queue:
      // a profile transition awaiting this tail must not snapshot a rejected edit.
      onScopeRejected?.call();
      rethrow;
    } catch (_) {
      // A guarded caller can also opt into rollback for an ordinary failed
      // batch: an account transition may already be waiting on this tail.
      onMutationFailed?.call();
      rethrow;
    } finally {
      // Even a failed operation must release the next queued writer.
      completed.complete();
    }
  }

  Future<void> _persistEntityMutationsSerial(
    List<
        ({
          String type,
          String id,
          Map<String, dynamic>? payload,
          bool deleted,
        })> mutations, {
    bool createAutoSnapshot = true,
    Cap0160TagEditGuard? scopeGuard,
  }) async {
    if (mutations.isEmpty) return;

    final prefs = await _localState();
    // The queue may have waited through a profile transition. Never derive
    // a delta key or sync owner using a profile different from the editor's.
    if (scopeGuard != null && !scopeGuard.isCurrent) {
      throw const Cap0160ScopeChanged();
    }
    final changes = <String, String?>{};
    final now = DateTime.now();
    // Roll back in-memory sync projections if the atomic local write fails.
    final queueBefore = Map<String, CloudSyncOperation>.from(_syncQueue);
    final indexBefore = Map<String, String>.from(_syncIndex);

    for (final mutation in mutations) {
      final storageKey = _storageKeyForEntityType(mutation.type);
      if (storageKey == null ||
          _unreadableStorageKeys.contains(storageKey)) {
        continue;
      }

      changes[_entityDeltaKey(mutation.type, mutation.id)] = jsonEncode({
        'type': mutation.type,
        'id': mutation.id,
        'deleted': mutation.deleted,
        'payload': mutation.deleted ? null : mutation.payload,
      });

      final localKey = '${mutation.type}:${mutation.id}';
      if (mutation.deleted) {
        _syncIndex.remove(localKey);
        _syncQueue[localKey] = CloudSyncOperation(
          entityType: mutation.type,
          entityId: mutation.id,
          payload: null,
          updatedAt: now,
          deleted: true,
          ownerId: _activeAccountId,
        );
        continue;
      }

      final localPayload = mutation.payload;
      if (localPayload == null) continue;

      // The sync index hashes the compact local representation.
      // Media is materialized to Base64 only at the outbound upload boundary,
      // avoiding repeated large allocations during normal local saves.
      _syncIndex[localKey] = _syncPayloadHash(localPayload);
      _syncQueue[localKey] = CloudSyncOperation(
        entityType: mutation.type,
        entityId: mutation.id,
        payload: localPayload,
        updatedAt: now,
        ownerId: _activeAccountId,
      );
    }

    if (changes.isEmpty) return;

    changes[_syncQueueKey] = jsonEncode(
      _syncQueue.map((key, value) => MapEntry(key, value.toJson())),
    );
    changes[_syncIndexKey] = jsonEncode(_syncIndex);
    try {
      await prefs.writeBatch(changes);
    } catch (_) {
      _syncQueue
        ..clear()
        ..addAll(queueBefore);
      _syncIndex
        ..clear()
        ..addAll(indexBefore);
      rethrow;
    }

    // The canonical mutation is durable at this point. A best-effort
    // automatic snapshot must not turn a successful save into a false FAIL.
    if (createAutoSnapshot) {
      final snapshotsBefore = List<LocalBackupSnapshot>.from(localSnapshots);
      try {
        await _maybeCreateAutomaticSnapshot(prefs);
      } catch (error) {
        localSnapshots
          ..clear()
          ..addAll(snapshotsBefore);
        debugPrint('Automatic local snapshot unavailable: ${error.runtimeType}');
      }
    }
    _scheduleCloudSync();
  }

  Future<void> _persistEntityMutation({
    required String type,
    required String id,
    Map<String, dynamic>? payload,
    bool deleted = false,
    bool createAutoSnapshot = true,
    Cap0160TagEditGuard? scopeGuard,
    void Function()? onScopeRejected,
    void Function()? onMutationFailed,
  }) =>
      _persistEntityMutations(
        [
          (
            type: type,
            id: id,
            payload: payload,
            deleted: deleted,
          ),
        ],
        createAutoSnapshot: createAutoSnapshot,
        scopeGuard: scopeGuard,
        onScopeRejected: onScopeRejected,
        onMutationFailed: onMutationFailed,
      );

  Map<String, dynamic>? _localEntityPayload(
    String type,
    String id,
  ) {
    switch (type) {
      case 'item':
        for (final item in items) {
          if (item.id == id) return item.toJson();
        }
        return null;
      case 'journal':
        return journals[id]?.toLocalJson();
      case 'month':
        return months[id]?.toJson();
      case 'week':
        return weeks[id]?.toJson();
      case 'habit':
        for (final habit in habits) {
          if (habit.id == id) return habit.toJson();
        }
        return null;
      case 'birthday':
        for (final birthday in birthdays) {
          if (birthday.id == id) return birthday.toJson();
        }
        return null;
      case 'person':
        for (final person in people) {
          if (person.id == id) return person.toJson();
        }
        return null;
      case 'inbox':
        for (final entry in inbox) {
          if (entry.id == id) return entry.toJson();
        }
        return null;
      case 'shopping':
        for (final entry in shoppingItems) {
          if (entry.id == id) return entry.toJson();
        }
        return null;
      case 'workout_session':
        for (final entry in workoutSessions) {
          if (entry.id == id) return entry.toJson();
        }
        return null;
      case 'workout_plan':
        for (final entry in workoutPlans) {
          if (entry.id == id) return entry.toJson();
        }
        return null;
      case 'trash':
        for (final entry in trash) {
          if (entry.id == id) return entry.toJson();
        }
        return null;
      case 'preferences':
        return _cloudPreferencesPayload();
    }
    return null;
  }

  Future<void> _persistAppliedRemoteRecords(
    LocalStateStore prefs,
    Iterable<CloudRemoteRecord> records,
  ) async {
    final changes = <String, String?>{};
    var preferencesChanged = false;

    for (final record in records) {
      final localKey = record.localKey;
      _syncQueue.remove(localKey);

      if (record.entityType == 'preferences') {
        if (record.deletedAt == null) {
          preferencesChanged = true;
          _syncIndex[localKey] =
              _syncPayloadHash(_cloudPreferencesPayload());
        } else {
          _syncIndex.remove(localKey);
        }
        continue;
      }

      final storageKey = _storageKeyForEntityType(record.entityType);
      if (storageKey == null ||
          _unreadableStorageKeys.contains(storageKey)) {
        continue;
      }

      final payload = record.deletedAt == null
          ? _localEntityPayload(record.entityType, record.entityId)
          : null;
      changes[_entityDeltaKey(record.entityType, record.entityId)] =
          jsonEncode({
        'type': record.entityType,
        'id': record.entityId,
        'deleted': record.deletedAt != null,
        'payload': payload,
      });

      if (payload == null) {
        _syncIndex.remove(localKey);
      } else {
        _syncIndex[localKey] = _syncPayloadHash(payload);
      }
    }

    if (preferencesChanged) {
      changes[_preferencesKey] = jsonEncode(preferences.toJson());
    }
    changes[_syncQueueKey] = jsonEncode(
      _syncQueue.map((key, value) => MapEntry(key, value.toJson())),
    );
    changes[_syncIndexKey] = jsonEncode(_syncIndex);

    await prefs.writeBatch(changes);
  }

  Future<Uint8List> _createMediaThumbnail(
    Uint8List bytes, {
    int maxSide = 420,
    int quality = 46,
  }) async {
    try {
      final compressed = await FlutterImageCompress.compressWithList(
        bytes,
        minWidth: maxSide,
        minHeight: maxSide,
        quality: quality,
        format: CompressFormat.jpeg,
      );
      if (compressed.isNotEmpty) return compressed;
    } catch (_) {}
    return Uint8List.fromList(bytes);
  }

  Future<({List<DiarySketchPage> pages, bool changed})>
      _localizeSketchPages(
    List<DiarySketchPage> pages, {
    Future<String> Function(Uint8List bytes)? mediaWriter,
  }) async {
    var changed = false;
    final localizedPages = <DiarySketchPage>[];

    for (final page in pages) {
      final images = <DiarySketchImageElement>[];
      var pageChanged = false;

      for (final image in page.imageElements) {
        var next = image;
        if (image.imageBase64.isNotEmpty) {
          try {
            final bytes = base64Decode(image.imageBase64);
            final assetId = mediaWriter == null
                ? await MediaAssetStore.instance.put(bytes)
                : await mediaWriter(bytes);
            next = image.copyWith(
              imageBase64: '',
              mediaAssetId: assetId,
            );
            pageChanged = true;
          } catch (_) {
            // Preserve legacy inline media when it cannot be decoded.
          }
        }
        images.add(next);
      }

      localizedPages.add(
        pageChanged ? page.copyWith(imageElements: images) : page,
      );
      changed = changed || pageChanged;
    }

    return (pages: localizedPages, changed: changed);
  }

  Future<List<Map<String, dynamic>>> _portableSketchPages(
    List<DiarySketchPage> pages, {
    bool requireCompleteImages = false,
  }) async {
    final result = <Map<String, dynamic>>[];

    for (final page in pages) {
      final pageJson = Map<String, dynamic>.from(page.toJson());
      final images = <Map<String, dynamic>>[];

      for (final image in page.imageElements) {
        final imageJson = Map<String, dynamic>.from(image.toJson());
        if ((imageJson['imageBase64']?.toString().isEmpty ?? true) &&
            image.mediaAssetId.isNotEmpty) {
          final bytes =
              await MediaAssetStore.instance.read(image.mediaAssetId);
          if (bytes != null) {
            imageJson['imageBase64'] = base64Encode(bytes);
          } else if (requireCompleteImages) {
            throw StateError('vision_board_missing_media');
          }
        }
        if (requireCompleteImages) {
          final encoded = imageJson['imageBase64']?.toString() ?? '';
          if (encoded.isEmpty) {
            throw StateError('vision_board_missing_media');
          }
          try {
            if (base64Decode(encoded).isEmpty) {
              throw const FormatException('empty_media');
            }
          } catch (_) {
            throw StateError('vision_board_invalid_media');
          }
        }
        imageJson.remove('mediaAssetId');
        images.add(imageJson);
      }

      pageJson['imageElements'] = images;
      result.add(pageJson);
    }

    return result;
  }

  Future<bool> _migrateInlinePrivateMedia(
    LocalStateStore prefs, {
    bool persist = true,
    Future<String> Function(Uint8List bytes)? mediaWriter,
    Future<Uint8List?> Function(String assetId)? mediaReader,
  }) async {
    if (_unreadableStorageKeys.contains(_journalsKey)) return false;

    var changed = false;
    for (final entry in journals.entries.toList()) {
      final journal = entry.value;
      final blocks = <DiaryBlock>[];
      var journalChanged = false;

      for (final block in journal.blocks) {
        var next = block;
        var blockChanged = false;

        if (block.type == DiaryBlockType.photo) {
          var fullId = block.mediaAssetId;
          var thumbnailId = block.mediaThumbnailAssetId;

          if (block.imageBase64.isNotEmpty) {
            try {
              final bytes = base64Decode(block.imageBase64);
              fullId = mediaWriter == null
                  ? await MediaAssetStore.instance.put(bytes)
                  : await mediaWriter(bytes);

              final existingThumbnail = thumbnailId.isEmpty
                  ? null
                  : await (mediaReader == null
                      ? MediaAssetStore.instance.read(thumbnailId)
                      : mediaReader(thumbnailId));
              if (existingThumbnail == null) {
                final thumbnailBytes =
                    await _createMediaThumbnail(bytes);
                thumbnailId = mediaWriter == null
                    ? await MediaAssetStore.instance.put(thumbnailBytes)
                    : await mediaWriter(thumbnailBytes);
              }

              next = next.copyWith(
                imageBase64: '',
                mediaAssetId: fullId,
                mediaThumbnailAssetId: thumbnailId,
              );
              blockChanged = true;
            } catch (_) {
              // Preserve unreadable legacy Base64 instead of destroying it.
            }
          } else if (fullId.isNotEmpty) {
            final bytes = await (mediaReader == null
                ? MediaAssetStore.instance.read(fullId)
                : mediaReader(fullId));
            if (bytes != null) {
              final existingThumbnail = thumbnailId.isEmpty
                  ? null
                  : await (mediaReader == null
                      ? MediaAssetStore.instance.read(thumbnailId)
                      : mediaReader(thumbnailId));
              if (existingThumbnail == null) {
                final thumbnailBytes =
                    await _createMediaThumbnail(bytes);
                thumbnailId = mediaWriter == null
                    ? await MediaAssetStore.instance.put(thumbnailBytes)
                    : await mediaWriter(thumbnailBytes);
                next = next.copyWith(
                  mediaThumbnailAssetId: thumbnailId,
                );
                blockChanged = true;
              }
            }
          }
        }

        if (block.type == DiaryBlockType.voice &&
            block.audioBase64.isNotEmpty) {
          try {
            final bytes = base64Decode(block.audioBase64);
            final assetId = mediaWriter == null
                ? await MediaAssetStore.instance.put(bytes)
                : await mediaWriter(bytes);
            next = next.copyWith(
              audioBase64: '',
              mediaAssetId: assetId,
            );
            blockChanged = true;
          } catch (_) {
            // Preserve unreadable inline voice data instead of destroying it.
          }
        }

        if (next.pages.isNotEmpty) {
          final localized = await _localizeSketchPages(
            next.pages,
            mediaWriter: mediaWriter,
          );
          if (localized.changed) {
            next = next.copyWith(pages: localized.pages);
            blockChanged = true;
          }
        }

        blocks.add(next);
        journalChanged = journalChanged || blockChanged;
      }

      if (journalChanged) {
        journals[entry.key] = journal.copyWith(blocks: blocks);
        changed = true;
      }
    }

    if (changed && persist) {
      await prefs.setString(
        _journalsKey,
        jsonEncode(
          journals.map(
            (key, value) => MapEntry(key, value.toLocalJson()),
          ),
        ),
      );
    }
    return changed;
  }

  Future<Map<String, dynamic>> _portableJournalJson(
    DayJournal journal,
  ) async {
    final payload = Map<String, dynamic>.from(journal.toJson());
    final blocks = <Map<String, dynamic>>[];

    for (final block in journal.blocks) {
      final blockJson = Map<String, dynamic>.from(block.toJson());

      if (block.type == DiaryBlockType.photo) {
        if ((blockJson['imageBase64']?.toString().isEmpty ?? true) &&
            block.mediaAssetId.isNotEmpty) {
          final bytes =
              await MediaAssetStore.instance.read(block.mediaAssetId);
          if (bytes != null) {
            blockJson['imageBase64'] = base64Encode(bytes);
          }
        }
        blockJson.remove('mediaAssetId');
        blockJson.remove('mediaThumbnailAssetId');
      }

      if (block.type == DiaryBlockType.voice) {
        if ((blockJson['audioBase64']?.toString().isEmpty ?? true) &&
            block.mediaAssetId.isNotEmpty) {
          final bytes =
              await MediaAssetStore.instance.read(block.mediaAssetId);
          if (bytes != null) {
            blockJson['audioBase64'] = base64Encode(bytes);
          }
        }
        blockJson.remove('mediaAssetId');
        blockJson.remove('mediaThumbnailAssetId');
      }

      if (block.pages.isNotEmpty) {
        blockJson['pages'] = await _portableSketchPages(
          block.pages,
          requireCompleteImages: block.isPersonalVisionBoard,
        );
      }
      blocks.add(blockJson);
    }

    payload['blocks'] = blocks;
    return payload;
  }

  Future<SharedEntry> _localizeSharedThumbnail(
    SharedEntry entry,
  ) async {
    var next = entry;

    if (next.type == SharedEntryType.photo &&
        next.mediaThumbnailAssetId.isEmpty &&
        next.mediaThumbnailBase64.isNotEmpty) {
      final assetId = await MediaAssetStore.instance
          .importBase64(next.mediaThumbnailBase64);
      if (assetId != null) {
        next = next.copyWith(mediaThumbnailAssetId: assetId);
      }
    }

    if (next.sketchPages.isNotEmpty) {
      final localized = await _localizeSketchPages(next.sketchPages);
      if (localized.changed) {
        next = next.copyWith(sketchPages: localized.pages);
      }
    }

    return next;
  }

  Map<String, dynamic> _sharedLocalQueuePayload(
    SharedEntry entry,
  ) {
    final payload = Map<String, dynamic>.from(entry.toJson());
    if (entry.type == SharedEntryType.photo &&
        entry.mediaThumbnailAssetId.isNotEmpty) {
      payload['mediaThumbnailBase64'] = '';
      payload['_mediaThumbnailAssetId'] = entry.mediaThumbnailAssetId;
    }
    if (entry.sketchPages.isNotEmpty) {
      payload['sketchPages'] =
          entry.sketchPages.map((page) => page.toLocalJson()).toList();
    }
    return payload;
  }

  Future<Map<String, dynamic>> _materializeSharedQueuePayload(
    Map<String, dynamic> source,
  ) async {
    final payload = Map<String, dynamic>.from(source);
    final localAssetId =
        payload.remove('_mediaThumbnailAssetId')?.toString() ?? '';
    if ((payload['mediaThumbnailBase64']?.toString().isEmpty ?? true) &&
        localAssetId.isNotEmpty) {
      final bytes = await MediaAssetStore.instance.read(localAssetId);
      if (bytes != null) {
        payload['mediaThumbnailBase64'] = base64Encode(bytes);
      }
    }

    final rawPages = payload['sketchPages'];
    if (rawPages is List) {
      final pages = rawPages
          .whereType<Map>()
          .map(
            (value) => DiarySketchPage.fromJson(
              Map<String, dynamic>.from(value),
            ),
          )
          .toList();
      payload['sketchPages'] = await _portableSketchPages(pages);
    }

    return payload;
  }

  void _collectAssetIdsFromJson(dynamic value, Set<String> result) {
    if (value is Map) {
      for (final entry in value.entries) {
        final key = entry.key.toString().toLowerCase();
        final child = entry.value;
        if (key.contains('assetid') &&
            child is String &&
            child.trim().isNotEmpty) {
          result.add(child);
        }
        _collectAssetIdsFromJson(child, result);
      }
      return;
    }
    if (value is List) {
      for (final child in value) {
        _collectAssetIdsFromJson(child, result);
      }
    }
  }

  Future<void> _pruneUnreferencedMedia(LocalStateStore prefs) async {
    final referenced = <String>{};

    for (final journal in journals.values) {
      for (final block in journal.blocks) {
        if (block.mediaAssetId.isNotEmpty) referenced.add(block.mediaAssetId);
        if (block.mediaThumbnailAssetId.isNotEmpty) {
          referenced.add(block.mediaThumbnailAssetId);
        }
        for (final page in block.pages) {
          for (final image in page.imageElements) {
            if (image.mediaAssetId.isNotEmpty) {
              referenced.add(image.mediaAssetId);
            }
          }
        }
      }
    }

    _collectAssetIdsFromJson(
      trash.map((entry) => entry.toJson()).toList(),
      referenced,
    );

    for (final key in prefs.getKeys()) {
      final raw = prefs.getString(key);
      if (raw == null ||
          (key != _journalsKey && key != _trashKey && !raw.contains('AssetId'))) {
        continue;
      }
      try {
        final decoded = jsonDecode(raw);
        if ((key == _journalsKey && decoded is! Map) ||
            (key == _trashKey && decoded is! List)) {
          return;
        }
        _collectAssetIdsFromJson(decoded, referenced);
      } catch (_) {
        return; // Cannot establish complete reference set; do not delete media.
      }
    }

    if (kDebugMode) {
      final beforePrune = beforeMediaPruneForTesting;
      if (beforePrune != null) await beforePrune();
    }
    // A profile transition waits for this maintenance lease before changing
    // either working data or the archive. Do not start a prune if requested.
    if (_profileTransitionsInFlight != 0) return;
    await MediaAssetStore.instance.prune(referenced);
  }

  void _scheduleMediaMaintenance({
    Duration delay = const Duration(seconds: 3),
  }) {
    _mediaMaintenanceTimer?.cancel();
    _mediaMaintenanceTimer = Timer(
      delay,
      () => unawaited(_runMediaMaintenance()),
    );
  }

  @visibleForTesting
  Future<void> runMediaMaintenanceForTesting() => _runMediaMaintenance();

  @visibleForTesting
  static Future<void> Function()? beforeMediaPruneForTesting;

  Future<void> _runMediaMaintenance() async {
    if (_backupRestoreIdle != null ||
        _mediaMaintenanceIdle != null ||
        _profileTransitionsInFlight != 0) {
      return;
    }
    final idle = Completer<void>();
    _mediaMaintenanceIdle = idle;
    try {
      final prefs = await _localState();
      // A durable pending marker remains recovery's responsibility.
      if (prefs.getString(_backupRestoreTransactionKey) != null ||
          prefs.corruptKeys.isNotEmpty ||
          prefs.recoveredKeys.contains(_backupRestoreTransactionKey) ||
          prefs.recoveredKeys.contains(_accountProfilesKey)) {
        return;
      }
      // Archived account profiles contain nested JSON-encoded working data.
      // The active-profile reference collector cannot prove all of those
      // references. Retain media until a complete cross-profile GC exists.
      final archived = prefs.getString(_accountProfilesKey);
      if (archived != null) {
        final profiles = jsonDecode(archived);
        if (profiles is! Map || profiles.isNotEmpty) return;
      }
      await _pruneUnreferencedMedia(prefs);
    } catch (_) {
      // Media maintenance is best-effort and must never block app startup.
    } finally {
      _mediaMaintenanceIdle = null;
      idle.complete();
    }
  }

  Future<void> load() async {
    final prefs = await _localState();
    // Startup recovery shares the marker and media with manual restore.
    while (_backupRestoreIdle != null) {
      await _backupRestoreIdle!.future;
    }
    await _runExclusiveBackupRestore(
      () => _recoverInterruptedBackupRestore(prefs),
    );
    _activeAccountId = prefs.getString(_activeAccountKey);
    _localEntrySelected = prefs.getBool(_localEntrySelectedKey) == true;
    // The persisted working set is immediately usable. Cloud reconciliation
    // may later switch to another authenticated account, but startup/network
    // state must never hide already-local personal content.
    _accountScopeResolved = true;
    _unreadableStorageKeys
      ..clear()
      ..addAll(prefs.corruptKeys);

    items.clear();
    journals.clear();
    months.clear();
    weeks.clear();
    habits.clear();
    birthdays.clear();
    people.clear();
    localSnapshots.clear();
    inbox.clear();
    shoppingItems.clear();
    workoutSessions.clear();
    workoutPlans.clear();
    trash.clear();
    _syncQueue.clear();
    _syncIndex.clear();
    _explicitRestoreKeys.clear();
    final restoreOwner = _activeAccountId;
    if (restoreOwner != null) {
      final rawRestoreIntents =
          prefs.getString(_restoreIntentStorageKey(restoreOwner));
      if (rawRestoreIntents != null) {
        try {
          _explicitRestoreKeys.addAll(
            (jsonDecode(rawRestoreIntents) as List)
                .map((value) => value.toString())
                .where((value) => value.contains(':')),
          );
        } catch (_) {
          _unreadableStorageKeys.add(_restoreIntentStorageKey(restoreOwner));
        }
      }
    }
    _sharedAgendaSpaces.clear();
    _sharedAgendaEntriesBySpace.clear();
    _sharedAgendaDayIndex.clear();
    _sharedUnreadBySpace.clear();
    _unifiedRealtimeSpaceIds.clear();
    _pendingSharedChangeCount = 0;
    _pendingSharedInteractionCount = 0;
    _pendingSharedMediaCount = 0;
    preferences = const AgendaPreferences();

    T? decodeSection<T>(
      String key,
      T Function(dynamic value) parser,
    ) {
      final raw = prefs.getString(key);
      if (raw == null) return null;
      try {
        return parser(jsonDecode(raw));
      } catch (_) {
        _unreadableStorageKeys.add(key);
        return null;
      }
    }

    final parsedItems = decodeSection<List<AgendaItem>>(
      _itemsKey,
      (value) => (value as List)
          .map(
            (e) => AgendaItem.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
    );
    if (parsedItems != null) items.addAll(parsedItems);

    final parsedJournals = decodeSection<Map<String, DayJournal>>(
      _journalsKey,
      (value) => Map<String, dynamic>.from(value as Map).map(
        (key, raw) => MapEntry(
          key,
          DayJournal.fromJson(Map<String, dynamic>.from(raw as Map)),
        ),
      ),
    );
    if (parsedJournals != null) journals.addAll(parsedJournals);

    final parsedMonths = decodeSection<Map<String, MonthlyData>>(
      _monthsKey,
      (value) => Map<String, dynamic>.from(value as Map).map(
        (key, raw) => MapEntry(
          key,
          MonthlyData.fromJson(Map<String, dynamic>.from(raw as Map)),
        ),
      ),
    );
    if (parsedMonths != null) months.addAll(parsedMonths);

    final parsedWeeks = decodeSection<Map<String, WeekData>>(
      _weeksKey,
      (value) => Map<String, dynamic>.from(value as Map).map(
        (key, raw) => MapEntry(
          key,
          WeekData.fromJson(Map<String, dynamic>.from(raw as Map)),
        ),
      ),
    );
    if (parsedWeeks != null) weeks.addAll(parsedWeeks);

    final hadHabitsKey = prefs.containsKey(_habitsKey);
    final parsedHabits = decodeSection<List<HabitDefinition>>(
      _habitsKey,
      (value) => (value as List)
          .map(
            (e) => HabitDefinition.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
    );
    if (parsedHabits != null) habits.addAll(parsedHabits);

    final parsedBirthdays = decodeSection<List<BirthdayEntry>>(
      _birthdaysKey,
      (value) => (value as List)
          .map(
            (e) => BirthdayEntry.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
    );
    if (parsedBirthdays != null) birthdays.addAll(parsedBirthdays);

    final parsedPeople = decodeSection<List<PersonEntry>>(
      _peopleKey,
      (value) => (value as List)
          .map(
            (e) => PersonEntry.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
    );
    if (parsedPeople != null) people.addAll(parsedPeople);

    final parsedSnapshots = decodeSection<List<LocalBackupSnapshot>>(
      _snapshotsKey,
      (value) => (value as List)
          .map(
            (e) => LocalBackupSnapshot.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
    );
    if (parsedSnapshots != null) localSnapshots.addAll(parsedSnapshots);

    final parsedPreferences = decodeSection<AgendaPreferences>(
      _preferencesKey,
      (value) => AgendaPreferences.fromJson(
        Map<String, dynamic>.from(value as Map),
      ),
    );
    if (parsedPreferences != null) {
      preferences = parsedPreferences;
    } else if (!prefs.containsKey(_preferencesKey)) {
      preferences = const AgendaPreferences(onboardingDone: false);
    }

    final privacyGuard = decodeSection<Map<String, dynamic>>(
      _privacyGuardKey,
      (value) => Map<String, dynamic>.from(value as Map),
    );
    if (privacyGuard != null) {
      preferences = preferences.copyWith(
        privacyLockEnabled:
            privacyGuard['privacyLockEnabled'] as bool? ??
                preferences.privacyLockEnabled,
        biometricUnlock:
            privacyGuard['biometricUnlock'] as bool? ??
                preferences.biometricUnlock,
        autoLockMinutes:
            privacyGuard['autoLockMinutes'] as int? ??
                preferences.autoLockMinutes,
        hideHomeDetails:
            privacyGuard['hideHomeDetails'] as bool? ??
                preferences.hideHomeDetails,
        pinSalt: privacyGuard['pinSalt'] as String?,
        pinHash: privacyGuard['pinHash'] as String?,
        clearPin: privacyGuard['pinSalt'] == null ||
            privacyGuard['pinHash'] == null,
      );
    } else if (parsedPreferences != null) {
      await prefs.setString(
        _privacyGuardKey,
        jsonEncode(_privacyGuardPayload()),
      );
    }

    final parsedInbox = decodeSection<List<InboxEntry>>(
      _inboxKey,
      (value) => (value as List)
          .map(
            (e) => InboxEntry.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
    );
    if (parsedInbox != null) inbox.addAll(parsedInbox);

    final parsedShopping = decodeSection<List<ShoppingItem>>(
      _shoppingKey,
      (value) => (value as List)
          .map(
            (e) => ShoppingItem.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
    );
    if (parsedShopping != null) shoppingItems.addAll(parsedShopping);

    final parsedWorkouts = decodeSection<Map<String, dynamic>>(
      _workoutsKey,
      (value) => Map<String, dynamic>.from(value as Map),
    );
    if (parsedWorkouts != null) {
      workoutSessions.addAll(
        (parsedWorkouts['sessions'] as List? ?? const [])
            .whereType<Map>()
            .map(
              (value) => WorkoutSession.fromJson(
                Map<String, dynamic>.from(value),
              ),
            ),
      );
      workoutPlans.addAll(
        (parsedWorkouts['plans'] as List? ?? const [])
            .whereType<Map>()
            .map(
              (value) => WorkoutPlan.fromJson(
                Map<String, dynamic>.from(value),
              ),
            ),
      );
    }

    final parsedTrash = decodeSection<List<TrashEntry>>(
      _trashKey,
      (value) => (value as List)
          .map(
            (e) => TrashEntry.fromJson(
              Map<String, dynamic>.from(e as Map),
            ),
          )
          .toList(),
    );
    if (parsedTrash != null) {
      for (final entry in parsedTrash) {
        trash.add(await _localizeTrashEntry(entry));
      }
    }

    final parsedQueue = decodeSection<Map<String, CloudSyncOperation>>(
      _syncQueueKey,
      (value) => Map<String, dynamic>.from(value as Map).map(
        (key, raw) => MapEntry(
          key,
          CloudSyncOperation.fromJson(
            Map<String, dynamic>.from(raw as Map),
          ),
        ),
      ),
    );
    if (parsedQueue != null) _syncQueue.addAll(parsedQueue);

    final parsedIndex = decodeSection<Map<String, String>>(
      _syncIndexKey,
      (value) => Map<String, String>.from(
        Map<String, dynamic>.from(value as Map),
      ),
    );
    if (parsedIndex != null) _syncIndex.addAll(parsedIndex);

    if (!hadHabitsKey && !_unreadableStorageKeys.contains(_habitsKey)) {
      habits.addAll(_starterHabits());
    }

    await _applyEntityDeltas(prefs);
    await _migrateInlinePrivateMedia(prefs);
    _invalidateDayIndex();
    await _loadSharedUnreadCounts(prefs);
    await refreshSharedAgendaCache(notify: false);
    await refreshPendingSharedCount(notify: false);
    await refreshPendingSharedInteractionCount(notify: false);
    await _migrateSharedMediaQueues(prefs);
    await refreshPendingSharedMediaCount(notify: false);
    _scheduleMediaMaintenance();
  }

  Future<void> _migrateSharedMediaQueues(
    LocalStateStore prefs,
  ) async {
    final ownerId = _activeAccountId;
    if (ownerId == null) return;
    final prefix = 'shared_media_pending_${ownerId}_';
    final keys =
        prefs.getKeys().where((key) => key.startsWith(prefix)).toList();
    for (final key in keys) {
      final spaceId = key.substring(prefix.length);
      if (spaceId.isEmpty) continue;
      await loadSharedMediaPendingUploads(spaceId);
    }
  }

  Map<String, dynamic> _readAccountProfiles(LocalStateStore prefs) {
    final raw = prefs.getString(_accountProfilesKey);
    if (raw == null) return <String, dynamic>{};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      _unreadableStorageKeys.add(_accountProfilesKey);
      throw const FormatException('account_profiles_unreadable');
    }
  }

  Map<String, dynamic> _captureWorkingProfile(
    LocalStateStore prefs,
  ) {
    final result = <String, dynamic>{};
    for (final key in _workingStorageKeys) {
      final raw = prefs.getString(key);
      if (raw != null) result[key] = raw;
    }
    return result;
  }

  Map<String, String?> _workingProfileChanges(
    Map<String, dynamic> profile,
  ) {
    return {
      for (final key in _workingStorageKeys)
        key: profile[key] is String ? profile[key] as String : null,
    };
  }

  Map<String, String?> _currentWorkingStateChanges() => {
        _itemsKey: jsonEncode(items.map((e) => e.toJson()).toList()),
        _journalsKey: jsonEncode(
          journals.map((k, v) => MapEntry(k, v.toLocalJson())),
        ),
        _monthsKey:
            jsonEncode(months.map((k, v) => MapEntry(k, v.toJson()))),
        _weeksKey:
            jsonEncode(weeks.map((k, v) => MapEntry(k, v.toJson()))),
        _habitsKey: jsonEncode(habits.map((e) => e.toJson()).toList()),
        _birthdaysKey: jsonEncode(birthdays.map((e) => e.toJson()).toList()),
        _peopleKey: jsonEncode(people.map((e) => e.toJson()).toList()),
        _preferencesKey: jsonEncode(preferences.toJson()),
        _inboxKey: jsonEncode(inbox.map((e) => e.toJson()).toList()),
        _shoppingKey:
            jsonEncode(shoppingItems.map((e) => e.toJson()).toList()),
        _workoutsKey: jsonEncode({
          'sessions': workoutSessions.map((e) => e.toJson()).toList(),
          'plans': workoutPlans.map((e) => e.toJson()).toList(),
        }),
        _trashKey: jsonEncode(trash.map((e) => e.toJson()).toList()),
        _privacyGuardKey: jsonEncode(_privacyGuardPayload()),
      };

  Future<void> activateCloudAccount(String? accountId) async {
    final prefs = await _localState();
    if (_activeAccountId == accountId) {
      if (accountId != null) {
        _bindPendingOperationsTo(accountId);
        await _persistSyncMetadata(prefs);
      }
      if (!_accountScopeResolved) {
        _accountScopeResolved = true;
        _notifyShellChanged();
        _notifyAllDataChanged();
      }
      return;
    }

    // Invalidate open private edit dialogs before switching profiles.
    _accountScopeEpoch++;
    _accountScopeTransitioning = true;
    _profileTransitionsInFlight++;
    try {
      // No archive/working-set change while an older GC holds its references.
      final maintenance = _mediaMaintenanceIdle;
      if (maintenance != null) await maintenance.future;
      // Drain already queued private writes before moving profile data.
      // CAP-0160 writers recheck their epoch after the queue and roll back
      // rejected projections before this barrier is released.
      await _localMutationTail;
      // The launcher retains preview text outside the app's privacy gate.
      await HomeWidgetBridge.instance.clear();
      await _compactActiveEntityDeltas(prefs);

      final profiles = _readAccountProfiles(prefs);
      final currentScope =
          _activeAccountId == null ? 'guest' : 'user:$_activeAccountId';
      final currentProfile = _captureWorkingProfile(prefs);
      profiles[currentScope] = currentProfile;

      final targetScope =
          accountId == null ? 'guest' : 'user:$accountId';

      // Guest and authenticated scopes are deliberately isolated. Signing in
      // must never claim, merge or erase guest content implicitly.
      final rawTarget = profiles[targetScope];
      final target = rawTarget is Map
          ? Map<String, dynamic>.from(rawTarget)
          : <String, dynamic>{};

      final changes = <String, String?>{
        _accountProfilesKey: jsonEncode(profiles),
        ..._workingProfileChanges(target),
        _activeAccountKey: accountId,
      };

      // Archive the previous profile, activate the target profile and move the
      // active-account pointer in one Sembast transaction. A crash cannot leave
      // a partially switched working set.
      await prefs.writeBatch(changes);

      await load();

      if (accountId != null) {
        _activeAccountId = accountId;
        _bindPendingOperationsTo(accountId);
        await _persistSyncMetadata(prefs);
      }

      _accountScopeResolved = true;
      // Profile is now loaded. Native listeners and the launcher must observe
      // a ready scope, not the transition state used to reject stale writes.
      _accountScopeTransitioning = false;
      _notifyShellChanged();
      _notifyAllDataChanged();
      // Native launcher integration is best-effort; never break account changes.
      try {
        await HomeWidgetBridge.instance.sync(this);
      } catch (_) {
        // Locale/platform setup can be unavailable during startup or tests.
      }
    } finally {
      _accountScopeTransitioning = false;
      _profileTransitionsInFlight--;
    }
  }

  Future<void> continueWithoutAccount() async {
    if (_activeAccountId != null) {
      await activateCloudAccount(null);
    }

    final prefs = await _localState();
    final changed = !_localEntrySelected || !_accountScopeResolved;
    _localEntrySelected = true;
    _accountScopeResolved = true;
    await prefs.setBool(_localEntrySelectedKey, true);

    if (changed) {
      _notifyShellChanged();
      _notifyAllDataChanged();
    }
  }

  Future<void> eraseLocalCloudAccount(String accountId) async {
    final ownerId = accountId.trim();
    if (ownerId.isEmpty) return;

    // This operation activates the guest profile even if another account
    // was selected; prevent any in-flight private tag write in that window.
    _accountScopeEpoch++;
    _accountScopeTransitioning = true;
    _profileTransitionsInFlight++;
    try {
      // No archive/working-set change while an older GC holds its references.
      final maintenance = _mediaMaintenanceIdle;
      if (maintenance != null) await maintenance.future;
      // Drain already queued private writes before moving profile data.
      // CAP-0160 writers recheck their epoch after the queue and roll back
      // rejected projections before this barrier is released.
      await _localMutationTail;
      final prefs = await _localState();

      // Clear every app notification before replacing the working set. Guest
      // reminders are reconciled again after the switch, so reminders belonging
      // to the erased account cannot survive on the device.
      if (_activeAccountId == ownerId) {
        await HomeWidgetBridge.instance.clear();
        await NotificationService.instance.cancelAll();
      }

      Map<String, dynamic> profiles;
      try {
        profiles = _readAccountProfiles(prefs);
      } catch (_) {
        profiles = <String, dynamic>{};
      }
      profiles.remove('user:$ownerId');

      final rawGuest = profiles['guest'];
      final guestProfile = rawGuest is Map
          ? Map<String, dynamic>.from(rawGuest)
          : <String, dynamic>{};

      final changes = <String, String?>{
        _accountProfilesKey: jsonEncode(profiles),
        ..._workingProfileChanges(guestProfile),
        _activeAccountKey: null,
      };
      if (prefs.getString(_legacyClaimedByKey) == ownerId) {
        changes[_legacyClaimedByKey] = null;
      }

      final scopeToken = _entityScopeToken(ownerId);
      final scopedPrefixes = <String>[
        '$_entityDeltaPrefix$scopeToken:',
        '$_sharedSyncCursorPrefix$scopeToken:',
        'shared_cache_${ownerId}_',
        'shared_pending_${ownerId}_',
        'shared_interactions_pending_${ownerId}_',
        'shared_media_pending_${ownerId}_',
        'shared_interactions_cache_${ownerId}_',
        '$_sharedMediaDeleteRetryPrefix$scopeToken:',
      ];
      final scopedExactKeys = <String>{
        '$_privateSyncCursorPrefix$scopeToken',
        '$_webReminderDeleteRetryPrefix$scopeToken',
        '$_restoreIntentPrefix$scopeToken',
        'shared_spaces_$ownerId',
        'shared_unread_$ownerId',
        'cloud_first_sync_snapshot_$ownerId',
      };
      for (final key in prefs.getKeys()) {
        if (scopedExactKeys.contains(key) ||
            scopedPrefixes.any(key.startsWith)) {
          changes[key] = null;
        }
      }

      await prefs.writeBatch(changes);
      await load();

      _localEntrySelected = true;
      await prefs.setBool(_localEntrySelectedKey, true);
      _accountScopeResolved = true;
      if (!kIsWeb) {
        await reconcileReminders();
        await reconcileBirthdayReminders();
      }
      // Erasure also switches to the guest profile. Publish the ready state
      // before Android calendar listeners and HomeWidgetBridge are notified.
      _accountScopeTransitioning = false;
      _notifyShellChanged();
      _notifyAllDataChanged();
      // Native launcher integration is best-effort; never break account changes.
      try {
        await HomeWidgetBridge.instance.sync(this);
      } catch (_) {
        // Locale/platform setup can be unavailable during startup or tests.
      }
    } finally {
      _accountScopeTransitioning = false;
      _profileTransitionsInFlight--;
    }
  }

  void _bindPendingOperationsTo(String ownerId) {
    for (final entry in _syncQueue.entries.toList()) {
      final operation = entry.value;
      if (operation.ownerId == ownerId) continue;
      if (operation.ownerId != null && operation.ownerId != ownerId) {
        continue;
      }
      _syncQueue[entry.key] = CloudSyncOperation(
        entityType: operation.entityType,
        entityId: operation.entityId,
        payload: operation.payload,
        updatedAt: operation.updatedAt,
        deleted: operation.deleted,
        ownerId: ownerId,
      );
    }
  }

  void _scheduleCloudSync() {
    final cloud = CloudSyncService.instance;
    if (!cloud.signedIn || _activeAccountId != cloud.userId) return;
    _syncDebounceTimer?.cancel();
    _syncDebounceTimer = Timer(
      const Duration(milliseconds: 900),
      () => unawaited(syncCloud()),
    );
  }

  Map<String, dynamic> _privacyGuardPayload() => {
        'privacyLockEnabled': preferences.privacyLockEnabled,
        'biometricUnlock': preferences.biometricUnlock,
        'autoLockMinutes': preferences.autoLockMinutes,
        'hideHomeDetails': preferences.hideHomeDetails,
        'pinSalt': preferences.pinSalt,
        'pinHash': preferences.pinHash,
      };

  Map<String, dynamic> _cloudPreferencesPayload() {
    return Map<String, dynamic>.from(preferences.toJson())
      ..remove('privacyLockEnabled')
      ..remove('biometricUnlock')
      ..remove('autoLockMinutes')
      ..remove('hideHomeDetails')
      ..remove('pinSalt')
      ..remove('pinHash')
      ..remove('onboardingDone');
  }

  Future<void> _queuePreferencesSync() async {
    final prefs = await _localState();
    final payload = _cloudPreferencesPayload();
    final key = 'preferences:main';
    _syncIndex[key] = _syncPayloadHash(payload);
    _syncQueue[key] = CloudSyncOperation(
      entityType: 'preferences',
      entityId: 'main',
      payload: payload,
      updatedAt: DateTime.now(),
      ownerId: _activeAccountId,
    );
    await _persistSyncMetadata(prefs);
    _scheduleCloudSync();
  }

  Future<Map<String, _LocalSyncEntity>> _currentSyncEntities({
    Set<String>? onlyKeys,
  }) async {
    final result = <String, _LocalSyncEntity>{};

    bool includes(String key) =>
        onlyKeys == null || onlyKeys.contains(key);

    void add(
      String type,
      String id,
      Map<String, dynamic> payload,
    ) {
      final entity = _LocalSyncEntity(
        entityType: type,
        entityId: id,
        payload: payload,
      );
      result[entity.localKey] = entity;
    }

    if (includes(_itemsKey)) {
      for (final item in items) {
        add('item', item.id, item.toJson());
      }
    }
    if (includes(_journalsKey)) {
      for (final entry in journals.entries) {
        add(
          'journal',
          entry.key,
          entry.value.toLocalJson(),
        );
      }
    }
    if (includes(_monthsKey)) {
      for (final entry in months.entries) {
        add('month', entry.key, entry.value.toJson());
      }
    }
    if (includes(_weeksKey)) {
      for (final entry in weeks.entries) {
        add('week', entry.key, entry.value.toJson());
      }
    }
    if (includes(_habitsKey)) {
      for (final habit in habits) {
        add('habit', habit.id, habit.toJson());
      }
    }
    if (includes(_birthdaysKey)) {
      for (final birthday in birthdays) {
        add('birthday', birthday.id, birthday.toJson());
      }
    }
    if (includes(_peopleKey)) {
      for (final person in people) {
        add('person', person.id, person.toJson());
      }
    }
    if (includes(_inboxKey)) {
      for (final entry in inbox) {
        add('inbox', entry.id, entry.toJson());
      }
    }
    if (includes(_shoppingKey)) {
      for (final entry in shoppingItems) {
        add('shopping', entry.id, entry.toJson());
      }
    }
    if (includes(_workoutsKey)) {
      for (final entry in workoutSessions) {
        add('workout_session', entry.id, entry.toJson());
      }
      for (final entry in workoutPlans) {
        add('workout_plan', entry.id, entry.toJson());
      }
    }
    if (includes(_trashKey)) {
      for (final entry in trash) {
        add('trash', entry.id, entry.toJson());
      }
    }
    if (includes(_preferencesKey)) {
      add('preferences', 'main', _cloudPreferencesPayload());
    }

    return result;
  }

  String _syncPayloadHash(Map<String, dynamic> payload) =>
      sha256.convert(utf8.encode(jsonEncode(payload))).toString();

  String? _storageKeyForEntityType(String type) => switch (type) {
        'item' => _itemsKey,
        'journal' => _journalsKey,
        'month' => _monthsKey,
        'week' => _weeksKey,
        'habit' => _habitsKey,
        'birthday' => _birthdaysKey,
        'person' => _peopleKey,
        'inbox' => _inboxKey,
        'shopping' => _shoppingKey,
        'workout_session' => _workoutsKey,
        'workout_plan' => _workoutsKey,
        'trash' => _trashKey,
        'preferences' => _preferencesKey,
        _ => null,
      };

  Future<void> _captureSyncChanges(
    LocalStateStore prefs, {
    bool forceAll = false,
    Set<String>? onlyKeys,
  }) async {
    final entities = await _currentSyncEntities(onlyKeys: onlyKeys);
    final now = DateTime.now();

    for (final entry in entities.entries) {
      final hash = _syncPayloadHash(entry.value.payload);
      if (forceAll || _syncIndex[entry.key] != hash) {
        final queuedPayload = entry.value.entityType == 'journal'
            ? (journals[entry.value.entityId]?.toLocalJson() ??
                entry.value.payload)
            : entry.value.payload;
        _syncQueue[entry.key] = CloudSyncOperation(
          entityType: entry.value.entityType,
          entityId: entry.value.entityId,
          payload: queuedPayload,
          updatedAt: now,
          ownerId: _activeAccountId,
        );
      }
    }

    for (final oldKey in _syncIndex.keys.toList()) {
      if (entities.containsKey(oldKey)) continue;
      final splitAt = oldKey.indexOf(':');
      if (splitAt <= 0) continue;
      final entityType = oldKey.substring(0, splitAt);
      final storageKey = _storageKeyForEntityType(entityType);
      if (onlyKeys != null &&
          (storageKey == null || !onlyKeys.contains(storageKey))) {
        continue;
      }
      _syncQueue[oldKey] = CloudSyncOperation(
        entityType: entityType,
        entityId: oldKey.substring(splitAt + 1),
        payload: null,
        updatedAt: now,
        deleted: true,
        ownerId: _activeAccountId,
      );
    }

    _replaceSyncIndex(
      entities,
      onlyKeys: onlyKeys,
    );
    await _persistSyncMetadata(prefs);
  }

  void _replaceSyncIndex(
    Map<String, _LocalSyncEntity> entities, {
    Set<String>? onlyKeys,
  }) {
    if (onlyKeys == null) {
      _syncIndex.clear();
    } else {
      _syncIndex.removeWhere((key, _) {
        final splitAt = key.indexOf(':');
        if (splitAt <= 0) return false;
        final storageKey =
            _storageKeyForEntityType(key.substring(0, splitAt));
        return storageKey != null && onlyKeys.contains(storageKey);
      });
    }

    _syncIndex.addEntries(
      entities.entries.map(
        (entry) => MapEntry(
          entry.key,
          _syncPayloadHash(entry.value.payload),
        ),
      ),
    );
  }

  Future<void> _persistSyncMetadata(
    LocalStateStore prefs, {
    Map<String, String?> extraChanges = const {},
  }) async {
    await prefs.writeBatch({
      _syncQueueKey: jsonEncode(
        _syncQueue.map((key, value) => MapEntry(key, value.toJson())),
      ),
      _syncIndexKey: jsonEncode(_syncIndex),
      ...extraChanges,
    });
  }

  Map<String, dynamic> _localDataPayload() =>
      _backupDomain.localDataPayload(this);

  Future<String> createBackupJson() async {
    await _verifyVisionBoardMediaForExport();
    return _backupDomain.createBackupJson(this);
  }

  // S11-D: ZIP and open export cannot claim complete private boards when
  // any referenced Sketchbook photo is missing. This is a read-only preflight;
  // ordinary sketches and existing media storage are unchanged.
  Future<void> _verifyVisionBoardMediaForExport() async {
    Future<void> verify(DiaryBlock block) async {
      if (!block.isPersonalVisionBoard) return;
      for (final page in block.pages) {
        for (final image in page.imageElements) {
          if (image.mediaAssetId.isNotEmpty) {
            final bytes = await MediaAssetStore.instance.read(
              image.mediaAssetId,
            );
            if (bytes == null || bytes.isEmpty) {
              throw StateError('vision_board_missing_media');
            }
          } else if (image.imageBase64.isNotEmpty) {
            try {
              if (base64Decode(image.imageBase64).isEmpty) {
                throw const FormatException('empty_image');
              }
            } catch (_) {
              throw StateError('vision_board_invalid_media');
            }
          } else {
            throw StateError('vision_board_missing_media');
          }
        }
      }
    }

    for (final journal in journals.values) {
      for (final block in journal.blocks) {
        await verify(block);
      }
    }
    // The Trash is part of the complete backup; preserve recoverability.
    for (final entry in trash) {
      if (entry.kind == TrashEntityKind.diaryBlock) {
        await verify(DiaryBlock.fromJson(entry.payload));
      } else if (entry.kind == TrashEntityKind.journal) {
        for (final block in DayJournal.fromJson(entry.payload).blocks) {
          await verify(block);
        }
      }
    }
  }

  Future<Uint8List> createBackupZip() async {
    await _verifyVisionBoardMediaForExport();
    return _backupDomain.createBackupZip(this);
  }

  Future<Uint8List> createOpenExportZip({
    AnnaStrings? strings,
  }) async {
    await _verifyVisionBoardMediaForExport();
    return _backupDomain.createOpenExportZip(
      this,
      strings: strings ?? AnnaStrings.forPreference(preferences.appLanguage),
    );
  }

  DecodedZipBackup _decodeAndValidateBackupZip(Uint8List bytes) =>
      _backupDomain.decodeAndValidateBackupZip(this, bytes);

  BackupSummary inspectBackupZip(Uint8List bytes) =>
      inspectBackup(_decodeAndValidateBackupZip(bytes).dataJson);

  // Both storage singletons are shared across AgendaStore instances.
  // A concurrent restore must never recover the first one's marker.
  static Completer<void>? _backupRestoreIdle;
  static Completer<void>? _mediaMaintenanceIdle;
  // LocalStateStore and MediaAssetStore are singletons; guard profile switches
  // across all AgendaStore instances, not just the visible store.
  static int _profileTransitionsInFlight = 0;

  @visibleForTesting
  static void Function()? beforeBackupRestoreForTesting;

  static Future<void> _runExclusiveBackupRestore(
    Future<void> Function() restore,
  ) => _runExclusiveMediaMutation(restore, isRestore: true);

  static Future<void> _runExclusiveMediaMutation(
    Future<void> Function() mutate, {
    required bool isRestore,
  }) async {
    if (isRestore) {
      if (_backupRestoreIdle != null) {
        throw StateError('backup_restore_in_progress');
      }
    } else {
      // Ordinary writers queue behind an active restore or media writer.
      while (_backupRestoreIdle != null) {
        await _backupRestoreIdle!.future;
      }
    }
    final idle = Completer<void>();
    _backupRestoreIdle = idle;
    try {
      // Claim before awaiting existing GC; no new GC may enter.
      final maintenance = _mediaMaintenanceIdle;
      if (maintenance != null) await maintenance.future;
      if (kDebugMode && isRestore) beforeBackupRestoreForTesting?.call();
      await mutate();
    } finally {
      _backupRestoreIdle = null;
      idle.complete();
    }
  }

  Future<void> restoreBackupZip(
    Uint8List bytes, {
    required bool merge,
  }) => _runExclusiveBackupRestore(
      () => _restoreBackupZipExclusively(bytes, merge: merge),
    );

  Future<void> _restoreBackupZipExclusively(
    Uint8List bytes, {
    required bool merge,
  }) async {
    final decoded = _decodeAndValidateBackupZip(bytes);
    final dataRoot = Map<String, dynamic>.from(
      jsonDecode(decoded.dataJson) as Map,
    );
    final dataPayload = Map<String, dynamic>.from(
      dataRoot['data'] as Map<String, dynamic>,
    );
    final declaredReferences = <String>{};
    _collectAssetIdsFromJson(dataPayload, declaredReferences);
    final missingFromBundle = declaredReferences
        .difference(decoded.media.keys.toSet());
    if (missingFromBundle.isNotEmpty) {
      final first = missingFromBundle.toList()..sort();
      throw FormatException(
        'backup_missing_referenced_media:${first.first}',
      );
    }

    final prefs = await _localState();
    await _recoverInterruptedBackupRestore(prefs);
    final restoreSession = _RestoreMediaStagingSession(prefs);
    await restoreSession.begin();

    try {
      final entries = decoded.media.entries.toList()
        ..sort((a, b) => a.key.compareTo(b.key));
      for (final entry in entries) {
        await restoreSession.stageNamed(entry.key, entry.value);
      }

      _injectRestoreFailureForTesting('after_staging');
      _injectRestoreFailureForTesting(
        'crash_after_staging',
        simulateCrash: true,
      );

      await _restoreBackupWithSession(
        decoded.dataJson,
        merge: merge,
        restoreSession: restoreSession,
      );
      await restoreSession.finish();
    } on _SimulatedRestoreCrash {
      // Simulates process death: leave marker/staging/canonical intent intact
      // so the next AgendaStore.load() proves deterministic recovery.
      rethrow;
    } catch (_) {
      await restoreSession.rollbackIfUncommitted();
      rethrow;
    }
  }

  BackupSummary inspectBackup(String raw) =>
      _backupDomain.inspectBackup(raw);

  Future<void> restoreBackup(
    String raw, {
    required bool merge,
  }) => _runExclusiveBackupRestore(
      () => _restoreBackupExclusively(raw, merge: merge),
    );

  Future<void> _restoreBackupExclusively(
    String raw, {
    required bool merge,
  }) async {
    final prefs = await _localState();
    await _recoverInterruptedBackupRestore(prefs);
    final restoreSession = _RestoreMediaStagingSession(prefs);
    await restoreSession.begin();

    try {
      await _restoreBackupWithSession(
        raw,
        merge: merge,
        restoreSession: restoreSession,
      );
      await restoreSession.finish();
    } on _SimulatedRestoreCrash {
      rethrow;
    } catch (_) {
      await restoreSession.rollbackIfUncommitted();
      rethrow;
    }
  }

  Future<void> _restoreBackupWithSession(
    String raw, {
    required bool merge,
    required _RestoreMediaStagingSession restoreSession,
  }) async {
    final decoded = jsonDecode(raw);
    final root = Map<String, dynamic>.from(decoded as Map);
    inspectBackup(raw);

    final payload =
        Map<String, dynamic>.from(root['data'] as Map<String, dynamic>);

    final incomingItems = (payload['items'] as List? ?? const [])
        .map(
          (e) => AgendaItem.fromJson(
            Map<String, dynamic>.from(e as Map),
          ),
        )
        .toList();
    final incomingJournals =
        Map<String, dynamic>.from(payload['journals'] as Map? ?? const {})
            .map(
      (k, v) => MapEntry(
        k,
        DayJournal.fromJson(Map<String, dynamic>.from(v as Map)),
      ),
    );
    final incomingMonths =
        Map<String, dynamic>.from(payload['months'] as Map? ?? const {}).map(
      (k, v) => MapEntry(
        k,
        MonthlyData.fromJson(Map<String, dynamic>.from(v as Map)),
      ),
    );
    final incomingWeeks =
        Map<String, dynamic>.from(payload['weeks'] as Map? ?? const {}).map(
      (k, v) => MapEntry(
        k,
        WeekData.fromJson(Map<String, dynamic>.from(v as Map)),
      ),
    );
    final incomingHabits = (payload['habits'] as List? ?? const [])
        .map(
          (e) => HabitDefinition.fromJson(
            Map<String, dynamic>.from(e as Map),
          ),
        )
        .toList();
    final incomingBirthdays = (payload['birthdays'] as List? ?? const [])
        .map(
          (e) => BirthdayEntry.fromJson(
            Map<String, dynamic>.from(e as Map),
          ),
        )
        .toList();
    final incomingPeople = (payload['people'] as List? ?? const [])
        .map(
          (e) => PersonEntry.fromJson(
            Map<String, dynamic>.from(e as Map),
          ),
        )
        .toList();
    final incomingInbox = (payload['inbox'] as List? ?? const [])
        .map(
          (e) => InboxEntry.fromJson(
            Map<String, dynamic>.from(e as Map),
          ),
        )
        .toList();
    final incomingShopping = (payload['shopping'] as List? ?? const [])
        .map(
          (e) => ShoppingItem.fromJson(
            Map<String, dynamic>.from(e as Map),
          ),
        )
        .toList();
    final incomingWorkoutSessions =
        (payload['workoutSessions'] as List? ?? const [])
            .whereType<Map>()
            .map(
              (e) => WorkoutSession.fromJson(
                Map<String, dynamic>.from(e),
              ),
            )
            .toList();
    final incomingWorkoutPlans =
        (payload['workoutPlans'] as List? ?? const [])
            .whereType<Map>()
            .map(
              (e) => WorkoutPlan.fromJson(
                Map<String, dynamic>.from(e),
              ),
            )
            .toList();
    final incomingTrash = <TrashEntry>[];
    for (final rawEntry in payload['trash'] as List? ?? const []) {
      if (rawEntry is! Map) continue;
      incomingTrash.add(
        await _localizeTrashEntry(
          TrashEntry.fromJson(Map<String, dynamic>.from(rawEntry)),
          mediaWriter: restoreSession.stageContent,
        ),
      );
    }
    final incomingPreferences = payload['preferences'] is Map
        ? AgendaPreferences.fromJson(
            Map<String, dynamic>.from(payload['preferences'] as Map),
          )
        : null;
    final backupContainsHabits = payload.containsKey('habits');

    // Parse first and keep a safety snapshot before touching the working set.
    await createLocalSnapshot(label: '@snapshot:before_restore');
    final prefs = await _localState();

    final previousItems = List<AgendaItem>.from(items);
    final previousJournals = Map<String, DayJournal>.from(journals);
    final previousMonths = Map<String, MonthlyData>.from(months);
    final previousWeeks = Map<String, WeekData>.from(weeks);
    final previousHabits = List<HabitDefinition>.from(habits);
    final previousBirthdays = List<BirthdayEntry>.from(birthdays);
    final previousPeople = List<PersonEntry>.from(people);
    final previousInbox = List<InboxEntry>.from(inbox);
    final previousShopping = List<ShoppingItem>.from(shoppingItems);
    final previousWorkoutSessions =
        List<WorkoutSession>.from(workoutSessions);
    final previousWorkoutPlans = List<WorkoutPlan>.from(workoutPlans);
    final previousTrash = List<TrashEntry>.from(trash);
    final previousPreferences = preferences;
    var structuredCommitted = false;

    try {
      if (merge) {
        final byId = {for (final item in items) item.id: item};
        for (final item in incomingItems) {
          byId[item.id] = item;
        }
        items
          ..clear()
          ..addAll(byId.values);

        journals.addAll(incomingJournals);
        months.addAll(incomingMonths);
        weeks.addAll(incomingWeeks);

        final habitsById = {for (final habit in habits) habit.id: habit};
        for (final habit in incomingHabits) {
          habitsById[habit.id] = habit;
        }
        habits
          ..clear()
          ..addAll(habitsById.values);

        final birthdaysById = {
          for (final birthday in birthdays) birthday.id: birthday,
        };
        for (final birthday in incomingBirthdays) {
          birthdaysById[birthday.id] = birthday;
        }
        birthdays
          ..clear()
          ..addAll(birthdaysById.values);

        final peopleById = {
          for (final person in people) person.id: person,
        };
        for (final person in incomingPeople) {
          peopleById[person.id] = person;
        }
        people
          ..clear()
          ..addAll(peopleById.values);

        final inboxById = {for (final entry in inbox) entry.id: entry};
        for (final entry in incomingInbox) {
          inboxById[entry.id] = entry;
        }
        inbox
          ..clear()
          ..addAll(inboxById.values);

        final shoppingById = {
          for (final item in shoppingItems) item.id: item,
        };
        for (final item in incomingShopping) {
          shoppingById[item.id] = item;
        }
        shoppingItems
          ..clear()
          ..addAll(shoppingById.values);

        final workoutSessionsById = {
          for (final item in workoutSessions) item.id: item,
        };
        for (final item in incomingWorkoutSessions) {
          workoutSessionsById[item.id] = item;
        }
        workoutSessions
          ..clear()
          ..addAll(workoutSessionsById.values);

        final workoutPlansById = {
          for (final item in workoutPlans) item.id: item,
        };
        for (final item in incomingWorkoutPlans) {
          workoutPlansById[item.id] = item;
        }
        workoutPlans
          ..clear()
          ..addAll(workoutPlansById.values);

        final trashById = {for (final entry in trash) entry.id: entry};
        for (final entry in incomingTrash) {
          trashById[entry.id] = entry;
        }
        trash
          ..clear()
          ..addAll(trashById.values);
      } else {
        items
          ..clear()
          ..addAll(incomingItems);
        journals
          ..clear()
          ..addAll(incomingJournals);
        months
          ..clear()
          ..addAll(incomingMonths);
        weeks
          ..clear()
          ..addAll(incomingWeeks);
        habits
          ..clear()
          ..addAll(incomingHabits);
        birthdays
          ..clear()
          ..addAll(incomingBirthdays);
        people
          ..clear()
          ..addAll(incomingPeople);
        inbox
          ..clear()
          ..addAll(incomingInbox);
        shoppingItems
          ..clear()
          ..addAll(incomingShopping);
        workoutSessions
          ..clear()
          ..addAll(incomingWorkoutSessions);
        workoutPlans
          ..clear()
          ..addAll(incomingWorkoutPlans);
        trash
          ..clear()
          ..addAll(incomingTrash);
        if (incomingPreferences != null) {
          preferences = incomingPreferences;
        }
      }

      if (habits.isEmpty && !backupContainsHabits) {
        habits.addAll(_starterHabits());
      }

      _invalidateDayIndex();

      // Convert portable inline media in memory first. The actual structured
      // state is committed only once all sections are ready.
      await _migrateInlinePrivateMedia(
        prefs,
        persist: false,
        mediaWriter: restoreSession.stageContent,
        mediaReader: restoreSession.readIncoming,
      );

      final requiredAssetIds = <String>{};
      _collectAssetIdsFromJson(
        _localDataPayload(),
        requiredAssetIds,
      );
      await restoreSession.promoteAndVerify(requiredAssetIds);

      _injectRestoreFailureForTesting('after_media_promotion');
      _injectRestoreFailureForTesting(
        'crash_after_media_promotion',
        simulateCrash: true,
      );

      final changes = <String, String?>{
        ..._currentWorkingStateChanges(),
        _forceFullSyncKey: 'true',
        for (final key in _activeEntityDeltaKeys(prefs)) key: null,
        _backupRestoreTransactionKey:
            restoreSession.structuredCommittedMarkerJson(),
      };
      await prefs.writeBatch(changes);
      structuredCommitted = true;
      _unreadableStorageKeys.removeAll(changes.keys);

      _injectRestoreFailureForTesting(
        'crash_after_structured_commit',
        simulateCrash: true,
      );
    } catch (_) {
      if (structuredCommitted) rethrow;

      items
        ..clear()
        ..addAll(previousItems);
      journals
        ..clear()
        ..addAll(previousJournals);
      months
        ..clear()
        ..addAll(previousMonths);
      weeks
        ..clear()
        ..addAll(previousWeeks);
      habits
        ..clear()
        ..addAll(previousHabits);
      birthdays
        ..clear()
        ..addAll(previousBirthdays);
      people
        ..clear()
        ..addAll(previousPeople);
      inbox
        ..clear()
        ..addAll(previousInbox);
      shoppingItems
        ..clear()
        ..addAll(previousShopping);
      workoutSessions
        ..clear()
        ..addAll(previousWorkoutSessions);
      workoutPlans
        ..clear()
        ..addAll(previousWorkoutPlans);
      trash
        ..clear()
        ..addAll(previousTrash);
      preferences = previousPreferences;
      _invalidateDayIndex();
      rethrow;
    }

    // Reminder changes happen only after the data transaction has committed.
    // Native notification failures must not turn an already committed restore
    // into a false rollback request.
    try {
      for (final item in previousItems) {
        await NotificationService.instance.cancel(item.id);
        await NotificationService.instance.cancel('${item.id}:primary');
        await NotificationService.instance.cancel('${item.id}:secondary');
      }
      for (final item in items) {
        await _syncReminders(item);
      }
      await reconcileBirthdayReminders();
    } catch (_) {
      // The restored canonical data is already durable. Reminder reconciliation
      // is retriable and must not invalidate the restore transaction.
    }

    // Force a complete queue rebuild after restore. If this fails, the
    // durable force-full-sync flag remains set so a later sync can retry.
    try {
      await _captureSyncChanges(
        prefs,
        forceAll: true,
      );
      await prefs.remove(_forceFullSyncKey);
      _scheduleCloudSync();
    } catch (_) {
      // Local restore is already safely committed. Cloud recovery will retry
      // from the durable marker on the next sync/resume.
    }

    _notifyShellChanged();
    _notifyAllDataChanged();
  }

  Future<void> createLocalSnapshot({
    String label = '@snapshot:manual',
  }) async {
    final prefs = await _localState();
    localSnapshots.insert(
      0,
      LocalBackupSnapshot(
        id: const Uuid().v4(),
        createdAt: DateTime.now(),
        label: label,
        data: jsonDecode(jsonEncode(_localDataPayload()))
            as Map<String, dynamic>,
      ),
    );
    if (localSnapshots.length > 5) {
      localSnapshots.removeRange(5, localSnapshots.length);
    }
    await _saveSnapshots(prefs);
    _notifyBackupChanged();
  }

  Future<void> _maybeCreateAutomaticSnapshot(
    LocalStateStore prefs,
  ) async {
    final now = DateTime.now();
    final shouldCreate = localSnapshots.isEmpty ||
        now.difference(localSnapshots.first.createdAt).inHours >= 6;
    if (!shouldCreate) return;

    localSnapshots.insert(
      0,
      LocalBackupSnapshot(
        id: const Uuid().v4(),
        createdAt: now,
        label: '@snapshot:auto',
        data: jsonDecode(jsonEncode(_localDataPayload()))
            as Map<String, dynamic>,
      ),
    );
    if (localSnapshots.length > 5) {
      localSnapshots.removeRange(5, localSnapshots.length);
    }
    await _saveSnapshots(prefs);
  }

  Future<void> _saveSnapshots(LocalStateStore prefs) async {
    await prefs.setString(
      _snapshotsKey,
      jsonEncode(localSnapshots.map((e) => e.toJson()).toList()),
    );
  }

  Future<void> restoreLocalSnapshot(String id) async {
    final snapshot = localSnapshots.firstWhere((e) => e.id == id);
    final document = {
      'format': _backupFormat,
      'schemaVersion': _backupSchemaVersion,
      'appVersion': _appVersion,
      'exportedAt': snapshot.createdAt.toIso8601String(),
      'data': snapshot.data,
    };
    await restoreBackup(jsonEncode(document), merge: false);
  }

  Future<void> deleteLocalSnapshot(String id) async {
    localSnapshots.removeWhere((e) => e.id == id);
    final prefs = await _localState();
    await _saveSnapshots(prefs);
    _notifyBackupChanged();
  }

  String createReadableExport({
    AnnaStrings? strings,
  }) =>
      _backupDomain.createReadableExport(
        this,
        strings: strings ?? AnnaStrings.forPreference(preferences.appLanguage),
      );

  void _invalidateDayIndex() {
    _dayIndexDirty = true;
    _invalidateUnifiedAgendaCache();
  }

  void _ensureDayIndex() {
    if (!_dayIndexDirty) return;
    _dayIndex.clear();
    for (final item in items) {
      (_dayIndex[dateKey(item.date)] ??= <AgendaItem>[]).add(item);
    }
    for (final dayItems in _dayIndex.values) {
      dayItems.sort((a, b) {
        final am =
            a.start == null ? 9999 : a.start!.hour * 60 + a.start!.minute;
        final bm =
            b.start == null ? 9999 : b.start!.hour * 60 + b.start!.minute;
        return am.compareTo(bm);
      });
    }
    _dayIndexDirty = false;
  }

  List<AgendaItem> forDay(DateTime date) {
    _ensureDayIndex();
    return List<AgendaItem>.unmodifiable(
      _dayIndex[dateKey(date)] ?? const <AgendaItem>[],
    );
  }

  Future<void> upsert(
    AgendaItem item, {
    bool synchronizeReminders = true,
  }) async {
    final index = items.indexWhere((e) => e.id == item.id);
    final previous = index < 0 ? null : items[index];
    if (index < 0) {
      items.add(item);
    } else {
      items[index] = item;
    }
    _invalidateDayIndex();
    try {
      await _persistEntityMutation(
        type: 'item',
        id: item.id,
        payload: item.toJson(),
      );
    } catch (_) {
      // Storage failed: never present an unsaved event as durable. Do not
      // overwrite a newer concurrent edit while rolling back this write.
      final currentIndex = items.indexWhere((e) => e.id == item.id);
      if (currentIndex >= 0 && identical(items[currentIndex], item)) {
        if (previous == null) {
          items.removeAt(currentIndex);
        } else {
          items[currentIndex] = previous;
        }
        _invalidateDayIndex();
        _notifyAgendaChanged();
      }
      rethrow;
    }
    // Text-only edits use the same canonical writer without cancelling or
    // re-scheduling existing notifications.
    if (synchronizeReminders) await _syncReminders(item);
    _notifyAgendaChanged();
  }

  Future<void> duplicateItem(AgendaItem item, {DateTime? date}) async {
    final copy = AgendaItem(
      id: const Uuid().v4(),
      title: item.title,
      note: item.note,
      date: date == null
          ? item.date
          : DateTime(date.year, date.month, date.day),
      type: item.type,
      category: item.category,
      reminderMinutesBefore: item.reminderMinutesBefore,
      secondaryReminderMinutesBefore: item.secondaryReminderMinutesBefore,
      start: item.start,
      end: item.end,
      done: false,
    );
    await upsert(copy);
  }

  Future<void> deleteItem(String id) async {
    await moveItemToTrash(id);
  }

  String _webReminderDeleteRetryStorageKey(String ownerId) =>
      '$_webReminderDeleteRetryPrefix${_entityScopeToken(ownerId)}';

  Future<void> _cancelWebPushReminderStableId(String stableId) async {
    final cloud = CloudSyncService.instance;
    final ownerId = _activeAccountId;
    if (!cloud.signedIn || ownerId == null || cloud.userId != ownerId) {
      return;
    }

    final prefs = await _localState();
    final key = _webReminderDeleteRetryStorageKey(ownerId);
    final pending = <String>{};
    final raw = prefs.getString(key);
    if (raw != null) {
      try {
        pending.addAll(
          (jsonDecode(raw) as List).map((value) => value.toString()),
        );
      } catch (_) {}
    }

    try {
      await cloud.cancelWebPushReminder(stableId);
      pending.remove(stableId);
    } catch (_) {
      pending.add(stableId);
    }

    if (pending.isEmpty) {
      await prefs.remove(key);
    } else {
      await prefs.setString(key, jsonEncode(pending.toList()));
    }
  }

  Future<void> _flushWebReminderDeleteRetries() async {
    final cloud = CloudSyncService.instance;
    final ownerId = _activeAccountId;
    if (!cloud.signedIn || ownerId == null || cloud.userId != ownerId) {
      return;
    }

    final prefs = await _localState();
    final key = _webReminderDeleteRetryStorageKey(ownerId);
    final raw = prefs.getString(key);
    if (raw == null) return;

    final remaining = <String>[];
    try {
      final stableIds =
          (jsonDecode(raw) as List).map((value) => value.toString()).toSet();
      for (final stableId in stableIds) {
        try {
          await cloud.cancelWebPushReminder(stableId);
        } catch (_) {
          remaining.add(stableId);
        }
      }
      if (remaining.isEmpty) {
        await prefs.remove(key);
      } else {
        await prefs.setString(key, jsonEncode(remaining));
      }
    } catch (_) {
      // Keep unreadable retry state rather than silently losing cleanup intent.
    }
  }

  Future<void> _cancelWebPushRemindersForItem(String itemId) async {
    await _cancelWebPushReminderStableId('$itemId:primary');
    await _cancelWebPushReminderStableId('$itemId:secondary');
  }

  Future<void> _syncReminders(
    AgendaItem item, {
    bool requestPermission = true,
  }) async {
    final start = item.start;
    final cloud = CloudSyncService.instance;
    final canSyncWebReminder = cloud.signedIn &&
        _activeAccountId != null &&
        cloud.userId == _activeAccountId;

    // Pulisce anche il vecchio ID usato dalla versione a promemoria singolo.
    await NotificationService.instance.cancel(item.id);

    if (start == null || item.done) {
      await NotificationService.instance.cancel('${item.id}:primary');
      await NotificationService.instance.cancel('${item.id}:secondary');
      await _cancelWebPushRemindersForItem(item.id);
      return;
    }

    final eventTime = DateTime(
      item.date.year,
      item.date.month,
      item.date.day,
      start.hour,
      start.minute,
    );

    Future<void> syncOne(String suffix, int? minutes) async {
      final stableId = '${item.id}:$suffix';

      if (minutes == null) {
        if (canSyncWebReminder) {
          await _cancelWebPushReminderStableId(stableId);
        }
        if (!kIsWeb) {
          await NotificationService.instance.cancel(stableId);
        }
        return;
      }

      final when = eventTime.subtract(Duration(minutes: minutes));

      // The backend reminder is account-scoped, not browser-scoped. Keep it
      // aligned even when the edit happens on Android so the iPhone/PWA cannot
      // retain an obsolete reminder until it is opened again.
      if (canSyncWebReminder) {
        try {
          if (when.isAfter(DateTime.now())) {
            await cloud.upsertWebPushReminder(
              stableId: stableId,
              title: item.title,
              body: minutes == 0
                  ? AnnaStrings.forPreference(preferences.appLanguage).d3('reminderNow')
                  : _reminderBody(minutes, item.title),
              when: when,
            );
          } else {
            await _cancelWebPushReminderStableId(stableId);
          }
        } catch (_) {
          // Cross-device reminder sync must never block local editing.
        }
      }

      if (kIsWeb) return;

      if (!when.isAfter(DateTime.now())) {
        await NotificationService.instance.cancel(stableId);
        return;
      }

      await NotificationService.instance.schedule(
        stableId: stableId,
        title: item.title,
        body: minutes == 0
            ? AnnaStrings.forPreference(preferences.appLanguage).d3('reminderNow')
            : _reminderBody(minutes, item.title),
        when: when,
        requestPermission: requestPermission,
        agendaActions: true,
      );
    }

    await syncOne('primary', item.reminderMinutesBefore);
    await syncOne('secondary', item.secondaryReminderMinutesBefore);
  }

  Future<void> reconcileReminders() async {
    for (final item in items) {
      await _syncReminders(
        item,
        requestPermission: false,
      );
    }
  }

  String _reminderBody(int minutes, String title) {
    final strings = AnnaStrings.forPreference(preferences.appLanguage);
    if (minutes == 1440) {
      return strings.d3Format('reminderTomorrow', {'title': title});
    }
    if (minutes == 120) {
      return strings.d3Format('reminderIn2Hours', {'title': title});
    }
    if (minutes == 60) {
      return strings.d3Format('reminderIn1Hour', {'title': title});
    }
    return strings.d3Format(
      'reminderInMinutes',
      {'minutes': minutes, 'title': title},
    );
  }

  Future<void> toggle(String id) async {
    final i = items.indexWhere((e) => e.id == id);
    if (i < 0) return;
    items[i] = items[i].copyWith(done: !items[i].done);
    _invalidateDayIndex();
    await _persistEntityMutation(
      type: 'item',
      id: items[i].id,
      payload: items[i].toJson(),
    );
    await _syncReminders(items[i]);
    _notifyAgendaChanged();
  }

  DayJournal journal(DateTime date) => journals[dateKey(date)] ?? const DayJournal();

  /// Serializes ordinary diary media writes and durable save with GC/restore.
  /// Call only after picker/caption, and await each put and the save.
  Future<void> withDiaryMediaTransaction(
    Future<void> Function(Future<String> Function(Uint8List) put) writeAndSave,
  ) => _runExclusiveMediaMutation(
      () => writeAndSave(MediaAssetStore.instance.put), isRestore: false);

  /// Stage and retain an editor image only after earlier GC/restore is idle.
  /// Pickers run before this lease; the editor owns the retain on success.
  static Future<String> retainDiaryDraftMedia(Uint8List bytes) async {
    late String assetId;
    await _runExclusiveMediaMutation(
      () async { assetId = await MediaAssetStore.instance.putForDraft(bytes); },
      isRestore: false,
    );
    return assetId;
  }

  /// Commits retained editor pages only after any older GC has completed.
  /// The editor keeps its draft media until the callback has succeeded.
  static Future<bool> commitDiaryDraft(Future<bool> Function() save) async {
    var saved = false;
    await _runExclusiveMediaMutation(
      () async { saved = await save(); },
      isRestore: false,
    );
    return saved;
  }

  Future<void> saveJournal(DateTime date, DayJournal journal, {
    Cap0160TagEditGuard? scopeGuard,
  }) async {
    if (scopeGuard != null && !scopeGuard.isCurrent) {
      throw const Cap0160ScopeChanged();
    }
    final key = dateKey(date);
    if (_unreadableStorageKeys.contains(_journalsKey)) {
      throw StateError('journal_storage_unavailable');
    }
    final previous = journals[key];
    journals[key] = journal;
    void rollbackRejectedJournal() {
      // Scope change may already have requested a transition; only touch
      // this exact in-memory projection, never a newly loaded profile.
      if (identical(journals[key], journal)) {
        if (previous == null) {
          journals.remove(key);
        } else {
          journals[key] = previous;
        }
        _notifyJournalChanged();
      }
    }
    try {
      await _persistEntityMutation(
        type: 'journal',
        id: key,
        payload: journal.toLocalJson(),
        scopeGuard: scopeGuard,
        onScopeRejected: rollbackRejectedJournal,
        onMutationFailed:
            scopeGuard == null ? null : rollbackRejectedJournal,
      );
    } catch (_) {
      rollbackRejectedJournal();
      rethrow;
    }
    _scheduleMediaMaintenance(
      delay: const Duration(seconds: 5),
    );
    _notifyJournalChanged();
    _schedulePhotoOcrForJournal(date, journal);
  }

  void _schedulePhotoOcrForJournal(
    DateTime date,
    DayJournal journal,
  ) {
    if (kIsWeb) return;
    for (final block in journal.blocks) {
      if (block.type != DiaryBlockType.photo ||
          block.ocrScanned ||
          !block.hasPhotoMedia ||
          _ocrInFlight.contains(block.id)) {
        continue;
      }
      unawaited(indexPhotoOcr(date, block.id));
    }
  }

  Future<Uint8List?> _photoOcrBytes(DiaryBlock block) async {
    if (block.mediaAssetId.isNotEmpty) {
      final stored = await MediaAssetStore.instance.read(block.mediaAssetId);
      if (stored != null && stored.isNotEmpty) return stored;
    }
    if (block.imageBase64.isNotEmpty) {
      try {
        final bytes = base64Decode(block.imageBase64);
        return bytes.isEmpty ? null : bytes;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  Future<bool> indexPhotoOcr(
    DateTime date,
    String blockId, {
    bool force = false,
  }) async {
    if (kIsWeb || _ocrInFlight.contains(blockId)) return false;

    final key = dateKey(date);
    final initialJournal = journals[key];
    if (initialJournal == null) return false;
    final initialIndex =
        initialJournal.blocks.indexWhere((block) => block.id == blockId);
    if (initialIndex < 0) return false;

    final source = initialJournal.blocks[initialIndex];
    if (source.type != DiaryBlockType.photo || !source.hasPhotoMedia) {
      return false;
    }
    if (source.ocrScanned && !force) return false;

    _ocrInFlight.add(blockId);
    try {
      final bytes = await _photoOcrBytes(source);
      if (bytes == null) return false;

      final recognized = await PhotoOcrService.instance.recognize(bytes);
      if (recognized == null) return false;

      final latestJournal = journals[key];
      if (latestJournal == null) return false;
      final latestIndex =
          latestJournal.blocks.indexWhere((block) => block.id == blockId);
      if (latestIndex < 0) return false;

      final latest = latestJournal.blocks[latestIndex];
      if (latest.type != DiaryBlockType.photo ||
          latest.mediaAssetId != source.mediaAssetId ||
          latest.imageBase64 != source.imageBase64) {
        return false;
      }

      final blocks = [...latestJournal.blocks];
      blocks[latestIndex] = latest.copyWith(
        ocrText: recognized,
        ocrScanned: true,
      );
      final updated = latestJournal.copyWith(blocks: blocks);
      journals[key] = updated;
      await _persistEntityMutation(
        type: 'journal',
        id: key,
        payload: updated.toLocalJson(),
      );
      _notifyJournalChanged();
      return true;
    } finally {
      _ocrInFlight.remove(blockId);
    }
  }

  Future<int> ensurePhotoOcrIndexed({
    int maxPerPass = 8,
  }) async {
    if (kIsWeb || _ocrBackfillRunning || maxPerPass <= 0) return 0;
    _ocrBackfillRunning = true;
    var processed = 0;
    try {
      final pending = <({DateTime date, String blockId})>[];
      final dates = journals.keys
          .map(DateTime.tryParse)
          .whereType<DateTime>()
          .toList()
        ..sort((a, b) => b.compareTo(a));

      for (final date in dates) {
        final journal = journals[dateKey(date)];
        if (journal == null) continue;
        for (final block in journal.blocks.reversed) {
          if (block.type == DiaryBlockType.photo &&
              block.hasPhotoMedia &&
              !block.ocrScanned) {
            pending.add((date: date, blockId: block.id));
            if (pending.length >= maxPerPass) break;
          }
        }
        if (pending.length >= maxPerPass) break;
      }

      for (final candidate in pending) {
        if (await indexPhotoOcr(candidate.date, candidate.blockId)) {
          processed++;
        }
      }
      return processed;
    } finally {
      _ocrBackfillRunning = false;
    }
  }

  Future<void> initializeCloudSync() async {
    _cloudSyncTimer?.cancel();

    final cloud = CloudSyncService.instance;
    if (cloud.initialized && cloud.signedIn) {
      await activateCloudAccount(cloud.userId);
    } else if (!_accountScopeResolved) {
      _accountScopeResolved = true;
      _notifyShellChanged();
      _notifyAllDataChanged();
    }

    // A missing/expired network session is not an implicit sign-out. The
    // active account working set remains locally usable until the user
    // explicitly disconnects it from Account & sync.
    if (cloud.signedIn) {
      await syncCloud(preferRemoteOnFirstSync: true);
      _scheduleDeferredSharedCloudSync();
    }

    // Reconcile private + shared state periodically in case Realtime or a
    // network transition was missed while the app stayed open.
    _cloudSyncTimer = Timer.periodic(
      const Duration(minutes: 5),
      (_) {
        if (CloudSyncService.instance.signedIn) {
          unawaited(syncAllCloud());
        }
      },
    );
  }

  Future<void> handleAppResumed() async {
    NotificationService.instance.configureLocalization(
      notificationLocalizationForPreference(preferences.appLanguage),
    );
    await NotificationService.instance.initialize();
    await reconcileReminders();

    final cloud = CloudSyncService.instance;
    if (!cloud.initialized) {
      await cloud.initialize();
    }

    if (cloud.initialized && cloud.signedIn) {
      await activateCloudAccount(cloud.userId);
    } else if (!_accountScopeResolved) {
      _accountScopeResolved = true;
      _notifyShellChanged();
      _notifyAllDataChanged();
    }

    if (cloud.signedIn) {
      await syncAllCloud();
      await PushNotificationService.instance.registerCurrentToken();
    }
    await reconcileBirthdayReminders();
  }

  void _scheduleDeferredSharedCloudSync() {
    _deferredCloudSyncTimer?.cancel();
    _deferredCloudSyncTimer = Timer(
      const Duration(milliseconds: 900),
      () => unawaited(_syncSharedCloudWork()),
    );
  }

  Future<void> _syncSharedCloudWork() async {
    final cloud = CloudSyncService.instance;
    if (!cloud.configured || !cloud.initialized || !cloud.signedIn) {
      return;
    }
    if (_activeAccountId != cloud.userId) return;

    _lastSharedSyncAttemptAt = DateTime.now();
    _lastSharedSyncError = null;
    _notifySyncChanged();

    try {
      // Pull first: a remote tombstone must be observed before an older
      // offline upsert can be flushed and accidentally resurrect content.
      await refreshSharedAgendaCache(
        pullRemote: true,
        notify: false,
      );

      await flushSharedMediaUploads();
      await flushSharedInteractionOperations();
      await flushSharedPendingOperations();
      await _flushSharedMediaDeleteRetries();
      await _flushWebReminderDeleteRetries();

      if (!cloud.signedIn ||
          cloud.userId == null ||
          _activeAccountId != cloud.userId) {
        return;
      }

      // Confirm the authoritative server state after the pending writes.
      await refreshSharedAgendaCache(pullRemote: true);
      await refreshPendingSharedCount();
      await refreshPendingSharedInteractionCount();
      await refreshPendingSharedMediaCount();

      if (_lastSharedSyncError == null) {
        _lastSharedSyncAt = DateTime.now();
      }
    } catch (error) {
      _recordSharedSyncError(error);
    } finally {
      _notifySyncChanged();
    }
  }

  Future<void> syncAllCloud({
    bool preferRemoteOnFirstSync = false,
  }) async {
    final cloud = CloudSyncService.instance;
    if (!cloud.configured || !cloud.initialized || !cloud.signedIn) {
      return;
    }

    await syncCloud(
      preferRemoteOnFirstSync: preferRemoteOnFirstSync,
    );
    await _syncSharedCloudWork();
  }

  Future<void> syncCloud({
    bool preferRemoteOnFirstSync = false,
  }) async {
    final cloud = CloudSyncService.instance;
    if (!cloud.configured || !cloud.initialized || !cloud.signedIn) return;
    if (_cloudSyncRunning) return;

    final ownerId = cloud.userId!;
    if (_activeAccountId != ownerId) {
      await activateCloudAccount(ownerId);
    }
    if (_activeAccountId != ownerId) return;

    final sessionEpoch = cloud.sessionEpoch;
    _cloudSyncRunning = true;
    cloud.markSyncStarted();

    try {
      final prefs = await _localState();
      final previousOwner = prefs.getString(_syncOwnerKey);
      final firstSyncForOwner = previousOwner != ownerId;

      final firstSnapshotKey = 'cloud_first_sync_snapshot_$ownerId';
      if (firstSyncForOwner &&
          prefs.getBool(firstSnapshotKey) != true &&
          (items.isNotEmpty ||
              journals.isNotEmpty ||
              months.isNotEmpty ||
              weeks.isNotEmpty ||
              inbox.isNotEmpty ||
              shoppingItems.isNotEmpty ||
              workoutSessions.isNotEmpty ||
              workoutPlans.isNotEmpty ||
              trash.isNotEmpty)) {
        await createLocalSnapshot(
          label: '@snapshot:before_cloud_sync',
        );
        await prefs.setBool(firstSnapshotKey, true);
      }

      final forceFullSync =
          prefs.getBool(_forceFullSyncKey) == true;
      if (forceFullSync || (firstSyncForOwner && _syncIndex.isEmpty)) {
        await _captureSyncChanges(
          prefs,
          forceAll: true,
        );
        _bindPendingOperationsTo(ownerId);
      }

      final cursorKey = _privateSyncCursorKey(ownerId);
      final storedCursor = _readSyncCursor(prefs, cursorKey);
      final requiresFullPull =
          forceFullSync || firstSyncForOwner || storedCursor == null;

      final remote = await cloud.pullPrivateRecords(
        updatedSince: requiresFullPull ? null : storedCursor,
      );

      if (cloud.sessionEpoch != sessionEpoch ||
          cloud.userId != ownerId ||
          _activeAccountId != ownerId) {
        return;
      }

      var remoteChanged = false;
      final appliedRemote = <CloudRemoteRecord>[];
      for (final record in remote) {
        final localOp = _syncQueue[record.localKey];
        final forceRemote = preferRemoteOnFirstSync && firstSyncForOwner;
        final remoteDeleted = record.deletedAt != null;
        final localDeleted = localOp?.deleted == true;
        final explicitRestore =
            localOp != null && _explicitRestoreKeys.contains(record.localKey);

        final bool remoteWins;
        if (forceRemote || localOp == null) {
          remoteWins = true;
        } else if (remoteDeleted && !localDeleted) {
          // A tombstone defeats a normal offline edit, but an explicit Trash
          // restore is allowed to revive the entity when its revision is newer.
          remoteWins = explicitRestore
              ? !localOp.updatedAt.isAfter(record.clientUpdatedAt)
              : true;
        } else if (!remoteDeleted && localDeleted) {
          remoteWins = false;
          if (!localOp.updatedAt.isAfter(record.clientUpdatedAt)) {
            _syncQueue[record.localKey] = CloudSyncOperation(
              entityType: localOp.entityType,
              entityId: localOp.entityId,
              payload: localOp.payload,
              updatedAt:
                  record.clientUpdatedAt.add(const Duration(microseconds: 1)),
              deleted: true,
              ownerId: localOp.ownerId,
            );
          }
        } else {
          remoteWins = !localOp.updatedAt.isAfter(record.clientUpdatedAt);
        }

        if (!remoteWins) continue;

        final changed = await _applyRemoteRecord(record);
        remoteChanged = remoteChanged || changed;
        _syncQueue.remove(record.localKey);
        if (explicitRestore) {
          await _clearExplicitRestoreIntents([record.localKey]);
        }
        appliedRemote.add(record);
      }

      if (remoteChanged) {
        await _migrateInlinePrivateMedia(
          prefs,
          persist: false,
        );
        _scheduleMediaMaintenance(delay: const Duration(seconds: 1));
      }
      if (appliedRemote.isNotEmpty) {
        await _persistAppliedRemoteRecords(prefs, appliedRemote);
      }

      final nextPrivateCursor = _nextSyncCursor(
        requiresFullPull ? null : storedCursor,
        remote.map((record) => record.clientUpdatedAt),
      );

      if (cloud.sessionEpoch != sessionEpoch ||
          cloud.userId != ownerId ||
          _activeAccountId != ownerId) {
        return;
      }

      final pendingSnapshot =
          Map<String, CloudSyncOperation>.from(_syncQueue)
            ..removeWhere(
              (_, operation) =>
                  operation.ownerId != null &&
                  operation.ownerId != ownerId,
            );

      final portablePending = <CloudSyncOperation>[];
      for (final operation in pendingSnapshot.values) {
        if (operation.entityType == 'journal' &&
            !operation.deleted &&
            operation.payload != null) {
          final journal = journals[operation.entityId] ??
              DayJournal.fromJson(operation.payload!);
          portablePending.add(
            CloudSyncOperation(
              entityType: operation.entityType,
              entityId: operation.entityId,
              payload: await _portableJournalJson(journal),
              updatedAt: operation.updatedAt,
              deleted: operation.deleted,
              ownerId: operation.ownerId,
            ),
          );
        } else if (operation.entityType == 'trash' &&
            !operation.deleted &&
            operation.payload != null) {
          TrashEntry? current;
          for (final entry in trash) {
            if (entry.id == operation.entityId) {
              current = entry;
              break;
            }
          }
          final source = current ?? TrashEntry.fromJson(operation.payload!);
          portablePending.add(
            CloudSyncOperation(
              entityType: operation.entityType,
              entityId: operation.entityId,
              payload: await _portableTrashJson(source),
              updatedAt: operation.updatedAt,
              deleted: operation.deleted,
              ownerId: operation.ownerId,
            ),
          );
        } else {
          portablePending.add(operation);
        }
      }

      await cloud.pushPrivateOperations(portablePending);

      if (cloud.sessionEpoch != sessionEpoch ||
          cloud.userId != ownerId ||
          _activeAccountId != ownerId) {
        return;
      }

      final pushedKeys = <String>[];
      for (final entry in pendingSnapshot.entries) {
        final current = _syncQueue[entry.key];
        if (current != null &&
            current.updatedAt == entry.value.updatedAt &&
            current.ownerId == entry.value.ownerId) {
          _syncQueue.remove(entry.key);
          pushedKeys.add(entry.key);
        }
      }
      await _clearExplicitRestoreIntents(pushedKeys);

      await _persistSyncMetadata(
        prefs,
        extraChanges: {
          _syncOwnerKey: ownerId,
          cursorKey: nextPrivateCursor.toIso8601String(),
          if (forceFullSync) _forceFullSyncKey: null,
        },
      );

      // Reconcile remote PWA reminder state after connectivity is confirmed.
      // Active items are rewritten from current local truth; deleted items are
      // covered by the durable stable-id retry set.
      await _flushWebReminderDeleteRetries();
      await reconcileReminders();

      cloud.markSyncSuccess();
      if (remoteChanged || pendingSnapshot.isNotEmpty) {
        _notifyAllDataChanged();
      }
    } catch (error) {
      cloud.markSyncError(error);
    } finally {
      _cloudSyncRunning = false;
    }
  }

  Future<bool> _applyRemoteRecord(CloudRemoteRecord record) async {
    if (record.deletedAt != null) {
      switch (record.entityType) {
        case 'item':
          final existed = items.any((e) => e.id == record.entityId);
          if (!existed) return false;
          items.removeWhere((e) => e.id == record.entityId);
          _invalidateDayIndex();
          await NotificationService.instance.cancel(record.entityId);
          await NotificationService.instance
              .cancel('${record.entityId}:primary');
          await NotificationService.instance
              .cancel('${record.entityId}:secondary');
          await _cancelWebPushRemindersForItem(record.entityId);
          return true;
        case 'journal':
          return journals.remove(record.entityId) != null;
        case 'month':
          return months.remove(record.entityId) != null;
        case 'week':
          return weeks.remove(record.entityId) != null;
        case 'habit':
          final before = habits.length;
          habits.removeWhere((e) => e.id == record.entityId);
          return habits.length != before;
        case 'birthday':
          final before = birthdays.length;
          birthdays.removeWhere((e) => e.id == record.entityId);
          await _cancelBirthdayReminder(record.entityId);
          return birthdays.length != before;
        case 'person':
          final before = people.length;
          people.removeWhere((e) => e.id == record.entityId);
          return people.length != before;
        case 'inbox':
          final before = inbox.length;
          inbox.removeWhere((e) => e.id == record.entityId);
          return inbox.length != before;
        case 'shopping':
          final before = shoppingItems.length;
          shoppingItems.removeWhere((e) => e.id == record.entityId);
          return shoppingItems.length != before;
        case 'workout_session':
          final before = workoutSessions.length;
          workoutSessions.removeWhere((e) => e.id == record.entityId);
          return workoutSessions.length != before;
        case 'workout_plan':
          final before = workoutPlans.length;
          workoutPlans.removeWhere((e) => e.id == record.entityId);
          return workoutPlans.length != before;
        case 'trash':
          final before = trash.length;
          trash.removeWhere((e) => e.id == record.entityId);
          final changed = trash.length != before;
          if (changed) signals.bumpLifecycle();
          return changed;
        case 'preferences':
          return false;
      }
    }

    final payload = record.payload;
    if (payload == null) return false;

    switch (record.entityType) {
      case 'item':
        final item = AgendaItem.fromJson(payload);
        final index = items.indexWhere((e) => e.id == item.id);
        if (index >= 0 &&
            _syncPayloadHash(items[index].toJson()) ==
                _syncPayloadHash(item.toJson())) {
          return false;
        }
        if (index < 0) {
          items.add(item);
        } else {
          items[index] = item;
        }
        _invalidateDayIndex();
        await _syncReminders(item);
        return true;
      case 'journal':
        final incoming = DayJournal.fromJson(payload);
        final current = journals[record.entityId];
        if (current != null &&
            _syncPayloadHash(current.toJson()) ==
                _syncPayloadHash(incoming.toJson())) {
          return false;
        }
        journals[record.entityId] = incoming;
        return true;
      case 'month':
        final incoming = MonthlyData.fromJson(payload);
        final current = months[record.entityId];
        if (current != null &&
            _syncPayloadHash(current.toJson()) ==
                _syncPayloadHash(incoming.toJson())) {
          return false;
        }
        months[record.entityId] = incoming;
        return true;
      case 'week':
        final incoming = WeekData.fromJson(payload);
        final current = weeks[record.entityId];
        if (current != null &&
            _syncPayloadHash(current.toJson()) ==
                _syncPayloadHash(incoming.toJson())) {
          return false;
        }
        weeks[record.entityId] = incoming;
        return true;
      case 'habit':
        final incoming = HabitDefinition.fromJson(payload);
        final index = habits.indexWhere((e) => e.id == incoming.id);
        if (index >= 0 &&
            _syncPayloadHash(habits[index].toJson()) ==
                _syncPayloadHash(incoming.toJson())) {
          return false;
        }
        if (index < 0) {
          habits.add(incoming);
        } else {
          habits[index] = incoming;
        }
        return true;
      case 'birthday':
        final incoming = BirthdayEntry.fromJson(payload);
        final index = birthdays.indexWhere((e) => e.id == incoming.id);
        if (index >= 0 &&
            _syncPayloadHash(birthdays[index].toJson()) ==
                _syncPayloadHash(incoming.toJson())) {
          return false;
        }
        if (index < 0) {
          birthdays.add(incoming);
        } else {
          birthdays[index] = incoming;
        }
        await _syncBirthdayReminder(incoming);
        return true;
      case 'person':
        final incoming = PersonEntry.fromJson(payload);
        final index = people.indexWhere((e) => e.id == incoming.id);
        if (index >= 0 &&
            _syncPayloadHash(people[index].toJson()) ==
                _syncPayloadHash(incoming.toJson())) {
          return false;
        }
        if (index < 0) {
          people.add(incoming);
        } else {
          people[index] = incoming;
        }
        return true;
      case 'inbox':
        final incoming = InboxEntry.fromJson(payload);
        final index = inbox.indexWhere((e) => e.id == incoming.id);
        if (index >= 0 &&
            _syncPayloadHash(inbox[index].toJson()) ==
                _syncPayloadHash(incoming.toJson())) {
          return false;
        }
        if (index < 0) {
          inbox.add(incoming);
        } else {
          inbox[index] = incoming;
        }
        return true;
      case 'shopping':
        final incoming = ShoppingItem.fromJson(payload);
        final index =
            shoppingItems.indexWhere((e) => e.id == incoming.id);
        if (index >= 0 &&
            _syncPayloadHash(shoppingItems[index].toJson()) ==
                _syncPayloadHash(incoming.toJson())) {
          return false;
        }
        if (index < 0) {
          shoppingItems.add(incoming);
        } else {
          shoppingItems[index] = incoming;
        }
        return true;
      case 'workout_session':
        final incoming = WorkoutSession.fromJson(payload);
        final index =
            workoutSessions.indexWhere((e) => e.id == incoming.id);
        if (index >= 0 &&
            _syncPayloadHash(workoutSessions[index].toJson()) ==
                _syncPayloadHash(incoming.toJson())) {
          return false;
        }
        if (index < 0) {
          workoutSessions.add(incoming);
        } else {
          workoutSessions[index] = incoming;
        }
        return true;
      case 'workout_plan':
        final incoming = WorkoutPlan.fromJson(payload);
        final index = workoutPlans.indexWhere((e) => e.id == incoming.id);
        if (index >= 0 &&
            _syncPayloadHash(workoutPlans[index].toJson()) ==
                _syncPayloadHash(incoming.toJson())) {
          return false;
        }
        if (index < 0) {
          workoutPlans.add(incoming);
        } else {
          workoutPlans[index] = incoming;
        }
        return true;
      case 'trash':
        final incoming = await _localizeTrashEntry(
          TrashEntry.fromJson(payload),
        );
        final index = trash.indexWhere((entry) => entry.id == incoming.id);
        if (index >= 0 &&
            _syncPayloadHash(trash[index].toJson()) ==
                _syncPayloadHash(incoming.toJson())) {
          return false;
        }
        if (index < 0) {
          trash.add(incoming);
        } else {
          trash[index] = incoming;
        }
        signals.bumpLifecycle();
        return true;
      case 'preferences':
        if (_syncPayloadHash(_cloudPreferencesPayload()) ==
            _syncPayloadHash(payload)) {
          return false;
        }
        preferences = preferences.copyWith(
          displayName: payload['displayName'] as String?,
          themeMode: AgendaThemeMode.values.firstWhere(
            (e) => e.name == payload['themeMode'],
            orElse: () => preferences.themeMode,
          ),
          palette: AgendaPalette.values.firstWhere(
            (e) => e.name == payload['palette'],
            orElse: () => preferences.palette,
          ),
          // A pre-HSV client omits these keys entirely. Preserve the local
          // color choice instead of interpreting absence as a reset.
          useCustomPalette: payload.containsKey('useCustomPalette')
              ? payload['useCustomPalette'] == true &&
                  (payload.containsKey('customColorValue')
                      ? payload['customColorValue'] is int &&
                          (payload['customColorValue'] as int) >= 0 &&
                          (payload['customColorValue'] as int) <= 0xFFFFFFFF
                      : true)
              : preferences.useCustomPalette,
          customColorValue: payload['customColorValue'] is int &&
                  (payload['customColorValue'] as int) >= 0 &&
                  (payload['customColorValue'] as int) <= 0xFFFFFFFF
              ? (payload['customColorValue'] as int) | 0xFF000000
              : preferences.customColorValue,
          colorIntensity: payload.containsKey('colorIntensity')
              ? AgendaColorIntensity.values.firstWhere(
                  (e) => e.name == payload['colorIntensity'],
                  orElse: () => AgendaColorIntensity.delicate,
                )
              : preferences.colorIntensity,
          showDailyQuote:
              payload['showDailyQuote'] as bool? ??
                  preferences.showDailyQuote,
          startTab: startTabFromStoredValue(
            payload['startTab'],
            fallback: preferences.startTab,
          ),
          defaultCategory: AgendaCategory.values.firstWhere(
            (e) => e.name == payload['defaultCategory'],
            orElse: () => preferences.defaultCategory,
          ),
          defaultEventMinutes:
              (payload['defaultEventMinutes'] as int?) ??
                  preferences.defaultEventMinutes,
          defaultPrimaryReminder:
              payload['defaultPrimaryReminder'] as int?,
          defaultSecondaryReminder:
              payload['defaultSecondaryReminder'] as int?,
          clearPrimaryReminder:
              payload['defaultPrimaryReminder'] == null,
          clearSecondaryReminder:
              payload['defaultSecondaryReminder'] == null,
          memoryCollections: payload.containsKey('memoryCollections')
              ? AgendaPreferences.fromJson(payload).memoryCollections
              : preferences.memoryCollections,
        );
        _notifyShellChanged();
        return true;
    }
    return false;
  }

  void setAgendaContentFilter(AgendaContentFilter value) {
    if (agendaContentFilter == value) return;
    agendaContentFilter = value;
    _invalidateUnifiedAgendaCache();
    _notifyAgendaAndSharedChanged();
  }

  List<UnifiedAgendaEntry> unifiedForDay(DateTime date) {
    final result = <UnifiedAgendaEntry>[];
    final key = dateKey(date);

    if (agendaContentFilter != AgendaContentFilter.sharedOnly) {
      _ensureDayIndex();
      result.addAll(
        (_dayIndex[key] ?? const <AgendaItem>[])
            .map(UnifiedAgendaEntry.private),
      );
    }

    if (agendaContentFilter != AgendaContentFilter.privateOnly) {
      result.addAll(
        _sharedAgendaDayIndex[key] ?? const <UnifiedAgendaEntry>[],
      );
    }

    result.sort(_compareUnifiedNewestFirst);
    return List<UnifiedAgendaEntry>.unmodifiable(result);
  }

  int _compareUnifiedNewestFirst(
    UnifiedAgendaEntry a,
    UnifiedAgendaEntry b,
  ) {
    final aHasTime = a.start != null;
    final bHasTime = b.start != null;
    if (aHasTime && bHasTime) {
      final time = b.sortMinutes.compareTo(a.sortMinutes);
      if (time != 0) return time;
    } else if (aHasTime != bHasTime) {
      return aHasTime ? -1 : 1;
    }

    final date = b.date.compareTo(a.date);
    if (date != 0) return date;
    return b.id.compareTo(a.id);
  }

  void _rebuildSharedAgendaDayIndex() {
    _sharedAgendaDayIndex.clear();
    _invalidateUnifiedAgendaCache();
    for (final space in _sharedAgendaSpaces.values) {
      for (final entry
          in _sharedAgendaEntriesBySpace[space.id] ?? const <SharedEntry>[]) {
        if (entry.type != SharedEntryType.appointment &&
            entry.type != SharedEntryType.task) {
          continue;
        }
        final unified = UnifiedAgendaEntry.shared(entry, space);
        (_sharedAgendaDayIndex[dateKey(entry.date)] ??=
                <UnifiedAgendaEntry>[])
            .add(unified);
      }
    }
    for (final dayEntries in _sharedAgendaDayIndex.values) {
      dayEntries.sort(_compareUnifiedNewestFirst);
    }
  }

  List<UnifiedAgendaEntry> unifiedUpcoming(DateTime now) {
    final result = unifiedAgendaItems.where((entry) {
      if (entry.done || entry.start == null) return false;
      final at = DateTime(
        entry.date.year,
        entry.date.month,
        entry.date.day,
        entry.start!.hour,
        entry.start!.minute,
      );
      return at.isAfter(now);
    }).toList()
      ..sort((a, b) {
        final at = DateTime(
          a.date.year,
          a.date.month,
          a.date.day,
          a.start!.hour,
          a.start!.minute,
        );
        final bt = DateTime(
          b.date.year,
          b.date.month,
          b.date.day,
          b.start!.hour,
          b.start!.minute,
        );
        return at.compareTo(bt);
      });
    return List<UnifiedAgendaEntry>.unmodifiable(result);
  }

  int unifiedMonthCount(int year, int month) {
    _ensureUnifiedAgendaCache();
    return _unifiedMonthCountCache['$year-$month'] ?? 0;
  }

  Future<void> refreshSharedAgendaCache({
    bool pullRemote = false,
    bool notify = true,
    String? targetSpaceId,
  }) async {
    final ownerId = _activeAccountId;
    if (ownerId == null) {
      _sharedAgendaSpaces.clear();
      _sharedAgendaEntriesBySpace.clear();
      _sharedAgendaDayIndex.clear();
      _invalidateUnifiedAgendaCache();
      if (notify) _notifySharedChanged();
      return;
    }

    final prefs = await _localState();
    final cloud = CloudSyncService.instance;
    List<SharedSpace> spaces = const [];
    var remoteSpacesLoaded = false;

    if (pullRemote && cloud.signedIn && cloud.userId == ownerId) {
      try {
        spaces = await cloud.listSharedSpaces();
        remoteSpacesLoaded = true;
        await prefs.setString(
          sharedSpacesCacheStorageKey,
          jsonEncode(
            spaces
                .map(
                  (space) => {
                    'id': space.id,
                    'owner_id': space.ownerId,
                    'name': space.name,
                    'role': space.role,
                    'created_at': space.createdAt.toIso8601String(),
                    'avatar_path': space.avatarPath,
                  },
                )
                .toList(),
          ),
        );
      } catch (error) {
        _recordSharedSyncError(error);
        spaces = const [];
      }
    }

    if (!remoteSpacesLoaded && spaces.isEmpty) {
      final rawSpaces = prefs.getString(sharedSpacesCacheStorageKey);
      if (rawSpaces != null) {
        try {
          spaces = (jsonDecode(rawSpaces) as List)
              .map((raw) => Map<String, dynamic>.from(raw as Map))
              .map(
                (raw) => SharedSpace.fromJson(
                  raw,
                  role: raw['role'] as String? ?? 'member',
                ),
              )
              .toList();
        } catch (_) {
          spaces = const [];
        }
      }
    }

    final nextEntries = <String, List<SharedEntry>>{};
    for (final space in spaces) {
      var entries = List<SharedEntry>.from(
        _sharedAgendaEntriesBySpace[space.id] ?? const <SharedEntry>[],
      );
      var hasBaseline = _sharedAgendaEntriesBySpace.containsKey(space.id);
      final latestRemoteByEntity = <String, SharedSpaceRecord>{};

      if (!hasBaseline) {
        final raw = prefs.getString(sharedCacheStorageKey(space.id));
        if (raw != null) {
          try {
            entries = (jsonDecode(raw) as List)
                .map(
                  (rawEntry) => SharedEntry.fromCacheJson(
                    Map<String, dynamic>.from(rawEntry as Map),
                  ),
                )
                .toList();
            hasBaseline = true;
          } catch (_) {
            entries = <SharedEntry>[];
          }
        }
      }

      final shouldPullSpace = pullRemote &&
          cloud.signedIn &&
          cloud.userId == ownerId &&
          (targetSpaceId == null || targetSpaceId == space.id);
      String? cursorKeyToPersist;
      DateTime? nextCursorToPersist;

      if (shouldPullSpace) {
        try {
          final cursorKey = _sharedSyncCursorKey(space.id);
          final storedCursor =
              hasBaseline ? _readSyncCursor(prefs, cursorKey) : null;
          final records = await cloud.pullSharedRecords(
            space.id,
            updatedSince: storedCursor,
          );

          if (storedCursor == null) {
            entries.clear();
          }

          for (final record in records) {
            if (record.entityType != 'shared_entry') continue;
            final previous = latestRemoteByEntity[record.entityId];
            if (previous == null ||
                record.clientUpdatedAt.isAfter(previous.clientUpdatedAt)) {
              latestRemoteByEntity[record.entityId] = record;
            }
            entries.removeWhere(
              (entry) => entry.id == record.entityId,
            );
            if (record.deletedAt == null && record.payload != null) {
              entries.add(
                SharedEntry.fromJson(
                  record.payload!,
                  updatedBy: record.updatedBy,
                  updatedAt: record.clientUpdatedAt,
                ),
              );
            }
          }

          cursorKeyToPersist = cursorKey;
          nextCursorToPersist = _nextSyncCursor(
            storedCursor,
            records.map((record) => record.clientUpdatedAt),
          );
        } catch (error) {
          _recordSharedSyncError(error);
          // Keep the current in-memory/disk baseline and pending overlay.
        }
      }

      var pending = await loadSharedPendingOperations(space.id);
      var pendingChanged = false;

      for (final remoteRecord in latestRemoteByEntity.values) {
        if (remoteRecord.deletedAt != null) {
          final before = pending.length;
          pending.removeWhere(
            (operation) => operation.entityId == remoteRecord.entityId,
          );
          if (pending.length != before) pendingChanged = true;
          await _discardSharedChildOperationsForEntry(
            space.id,
            remoteRecord.entityId,
          );
          await cancelSharedMediaUpload(
            spaceId: space.id,
            entryId: remoteRecord.entityId,
          );
          continue;
        }

        // A local delete is an explicit destructive intent. If the server has
        // a newer ordinary edit, advance the tombstone revision just beyond
        // that edit rather than dropping the delete and reviving the entry.
        for (var i = 0; i < pending.length; i++) {
          final operation = pending[i];
          if (operation.entityId != remoteRecord.entityId ||
              operation.action != SharedPendingAction.delete ||
              operation.updatedAt.isAfter(remoteRecord.clientUpdatedAt)) {
            continue;
          }
          pending[i] = SharedPendingOperation(
            action: SharedPendingAction.delete,
            entityId: operation.entityId,
            payload: operation.payload,
            updatedAt:
                remoteRecord.clientUpdatedAt.add(const Duration(microseconds: 1)),
          );
          pendingChanged = true;
        }
      }

      if (pendingChanged) {
        await _saveSharedPendingOperations(space.id, pending);
        await refreshPendingSharedCount(notify: false);
      }

      for (final operation in pending) {
        entries.removeWhere((entry) => entry.id == operation.entityId);
        if (operation.action == SharedPendingAction.upsert &&
            operation.payload != null) {
          entries.add(
            SharedEntry.fromJson(
              operation.payload!,
              updatedBy: ownerId,
              updatedAt: operation.updatedAt,
              mediaThumbnailAssetId:
                  operation.payload!['_mediaThumbnailAssetId']
                          ?.toString() ??
                      '',
            ),
          );
        }
      }

      final localizedEntries = <SharedEntry>[];
      for (final entry in entries) {
        localizedEntries.add(await _localizeSharedThumbnail(entry));
      }
      entries = localizedEntries;

      entries.sort((a, b) {
        final dateCompare = a.date.compareTo(b.date);
        if (dateCompare != 0) return dateCompare;
        final am =
            a.start == null ? 24 * 60 + 1 : a.start!.hour * 60 + a.start!.minute;
        final bm =
            b.start == null ? 24 * 60 + 1 : b.start!.hour * 60 + b.start!.minute;
        return am.compareTo(bm);
      });
      nextEntries[space.id] = entries;
      await prefs.writeBatch({
        sharedCacheStorageKey(space.id):
            jsonEncode(entries.map((entry) => entry.toCacheJson()).toList()),
        if (cursorKeyToPersist != null && nextCursorToPersist != null)
          cursorKeyToPersist: nextCursorToPersist.toIso8601String(),
      });
    }

    _sharedAgendaSpaces
      ..clear()
      ..addEntries(spaces.map((space) => MapEntry(space.id, space)));
    _sharedAgendaEntriesBySpace
      ..clear()
      ..addAll(nextEntries);
    _rebuildSharedAgendaDayIndex();

    final activeSpaceIds = spaces.map((space) => space.id).toSet();
    if (remoteSpacesLoaded && PrivateVaultService.instance.unlocked) {
      try {
        await SharedPasswordService.instance
            .reconcileMembershipWithSpaceIds(activeSpaceIds);
      } catch (_) {
        // Shared agenda refresh must stay available even if Vault cleanup
        // fails; the next Vault unlock/reconcile retries the purge.
      }
    }
    final staleUnreadIds = _sharedUnreadBySpace.keys
        .where((spaceId) => !activeSpaceIds.contains(spaceId))
        .toList();
    if (staleUnreadIds.isNotEmpty) {
      for (final spaceId in staleUnreadIds) {
        _sharedUnreadBySpace.remove(spaceId);
      }
      await _saveSharedUnreadCounts();
    }

    await _bindUnifiedRealtime(spaces);
    if (notify) _notifySharedChanged();
  }

  Future<void> _bindUnifiedRealtime(List<SharedSpace> spaces) async {
    final nextIds = spaces.map((space) => space.id).toSet();
    final cloud = CloudSyncService.instance;

    for (final oldId in _unifiedRealtimeSpaceIds.difference(nextIds).toList()) {
      await cloud.unsubscribeSharedSpace(
        spaceId: oldId,
        listenerKey: 'unified-agenda',
      );
      _unifiedRealtimeSpaceIds.remove(oldId);
    }

    if (!cloud.signedIn) return;
    for (final space in spaces) {
      cloud.subscribeSharedSpace(
        spaceId: space.id,
        listenerKey: 'unified-agenda',
        onUpdatedBy: (updatedBy) {
          if (updatedBy != null && updatedBy != cloud.userId) {
            _scheduleSharedNotificationFallback(space);
          }
        },
        onChanged: () {},
        onRecordChanged: (change) {
          unawaited(
            _applySharedRealtimeRecordChange(
              space,
              change,
            ),
          );
        },
      );
      _unifiedRealtimeSpaceIds.add(space.id);
    }
  }

  void _scheduleSharedNotificationFallback(SharedSpace space) {
    _sharedNotificationFallbackTimers.remove(space.id)?.cancel();
    _sharedNotificationFallbackTimers[space.id] = Timer(
      const Duration(seconds: 4),
      () {
        _sharedNotificationFallbackTimers.remove(space.id);
        final push = PushNotificationService.instance;
        if (push.hasRecentSharedPush(space.id)) return;

        // In an active PWA, the standards-based service worker owns visible
        // Web Push delivery. Realtime still updates the unread badge but must
        // not create a second browser notification.
        if (kIsWeb && WebPushService.instance.lastHealth?.ready == true) {
          unawaited(markSharedSpaceUnread(space.id));
          return;
        }

        // A registered FCM token is not proof that a push was delivered.
        // Realtime therefore remains a delayed fallback. If FCM arrives first,
        // this timer exits without duplicating the notification.
        push.noteRealtimeFallbackShown(space.id);
        unawaited(markSharedSpaceUnread(space.id));
        unawaited(
          NotificationService.instance.showSharedUpdate(
            spaceId: space.id,
            spaceName: space.name,
          ),
        );
      },
    );
  }

  Future<void> _applySharedRealtimeRecordChange(
    SharedSpace space,
    SharedRealtimeRecordChange change,
  ) async {
    if (_activeAccountId == null ||
        change.spaceId != space.id ||
        change.entityId.isEmpty) {
      return;
    }

    if (change.entityType == 'shared_credential') {
      await SharedPasswordService.instance.applyRealtimeChange(change);
      return;
    }

    if (change.entityType != 'shared_entry') {
      return;
    }

    var pending = await loadSharedPendingOperations(space.id);
    var localPending = pending
        .where((operation) => operation.entityId == change.entityId)
        .toList();

    if (change.deletedAt != null) {
      // Remote tombstones dominate ordinary offline edits. Shared entries do
      // not have a restore workflow, so keeping an upsert here would only
      // resurrect a deleted memory on the next reconnect.
      if (localPending.isNotEmpty) {
        pending.removeWhere(
          (operation) => operation.entityId == change.entityId,
        );
        await _saveSharedPendingOperations(space.id, pending);
        await refreshPendingSharedCount(notify: false);
      }
      await _discardSharedChildOperationsForEntry(
        space.id,
        change.entityId,
      );
      await cancelSharedMediaUpload(
        spaceId: space.id,
        entryId: change.entityId,
      );
    } else {
      final localDeleteIndex = pending.indexWhere(
        (operation) =>
            operation.entityId == change.entityId &&
            operation.action == SharedPendingAction.delete,
      );
      if (localDeleteIndex >= 0) {
        final localDelete = pending[localDeleteIndex];
        if (!localDelete.updatedAt.isAfter(change.clientUpdatedAt)) {
          pending[localDeleteIndex] = SharedPendingOperation(
            action: SharedPendingAction.delete,
            entityId: localDelete.entityId,
            payload: localDelete.payload,
            updatedAt:
                change.clientUpdatedAt.add(const Duration(microseconds: 1)),
          );
          await _saveSharedPendingOperations(space.id, pending);
        }
        return;
      }

      localPending = pending
          .where((operation) => operation.entityId == change.entityId)
          .toList();
      if (localPending.any(
        (operation) => operation.updatedAt.isAfter(change.clientUpdatedAt),
      )) {
        return;
      }
    }

    final entries = List<SharedEntry>.from(
      _sharedAgendaEntriesBySpace[space.id] ?? const <SharedEntry>[],
    )..removeWhere((entry) => entry.id == change.entityId);

    if (change.deletedAt == null && change.payload != null) {
      entries.add(
        await _localizeSharedThumbnail(
          SharedEntry.fromJson(
            change.payload!,
            updatedBy: change.updatedBy,
            updatedAt: change.clientUpdatedAt,
          ),
        ),
      );
    }

    entries.sort((a, b) {
      final dateCompare = a.date.compareTo(b.date);
      if (dateCompare != 0) return dateCompare;
      final am =
          a.start == null ? 24 * 60 + 1 : a.start!.hour * 60 + a.start!.minute;
      final bm =
          b.start == null ? 24 * 60 + 1 : b.start!.hour * 60 + b.start!.minute;
      return am.compareTo(bm);
    });

    _sharedAgendaEntriesBySpace[space.id] = entries;
    _rebuildSharedAgendaDayIndex();

    final prefs = await _localState();
    final cursorKey = _sharedSyncCursorKey(space.id);
    final current = _readSyncCursor(prefs, cursorKey);
    final next = _nextSyncCursor(
      current,
      [change.clientUpdatedAt],
    );
    await prefs.writeBatch({
      sharedCacheStorageKey(space.id):
          jsonEncode(entries.map((entry) => entry.toCacheJson()).toList()),
      cursorKey: next.toIso8601String(),
    });

    _notifySharedChanged();
  }

  Future<void> _cacheSharedAgendaEntries(
    String spaceId,
    List<SharedEntry> entries,
  ) async {
    final prefs = await _localState();
    await prefs.setString(
      sharedCacheStorageKey(spaceId),
      jsonEncode(entries.map((entry) => entry.toCacheJson()).toList()),
    );
  }

  String sharedCacheStorageKey(String spaceId) {
    final owner = _activeAccountId ?? 'guest';
    return 'shared_cache_${owner}_$spaceId';
  }

  String sharedPendingStorageKey(String spaceId) {
    final owner = _activeAccountId ?? 'guest';
    return 'shared_pending_${owner}_$spaceId';
  }
  String sharedInteractionPendingStorageKey(String spaceId) {
    final owner = _activeAccountId ?? 'guest';
    return 'shared_interactions_pending_${owner}_$spaceId';
  }

  String sharedMediaPendingStorageKey(String spaceId) {
    final owner = _activeAccountId ?? 'guest';
    return 'shared_media_pending_${owner}_$spaceId';
  }


  String get sharedSpacesCacheStorageKey {
    final owner = _activeAccountId ?? 'guest';
    return 'shared_spaces_$owner';
  }

  String get sharedUnreadStorageKey {
    final owner = _activeAccountId ?? 'guest';
    return 'shared_unread_$owner';
  }

  Future<void> _loadSharedUnreadCounts(LocalStateStore prefs) async {
    final raw = prefs.getString(sharedUnreadStorageKey);
    if (raw == null) return;
    try {
      final decoded = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      _sharedUnreadBySpace
        ..clear()
        ..addEntries(
          decoded.entries.map(
            (entry) => MapEntry(
              entry.key,
              max(0, (entry.value as num?)?.toInt() ?? 0),
            ),
          ),
        );
    } catch (_) {
      _sharedUnreadBySpace.clear();
    }
  }

  Future<void> _saveSharedUnreadCounts() async {
    final prefs = await _localState();
    await prefs.setString(
      sharedUnreadStorageKey,
      jsonEncode(_sharedUnreadBySpace),
    );
  }

  Future<void> markSharedSpaceUnread(
    String spaceId, {
    int amount = 1,
  }) async {
    if (_activeAccountId == null || amount <= 0) return;
    final next = min(999, sharedUnreadCount(spaceId) + amount);
    if (next == sharedUnreadCount(spaceId)) return;
    _sharedUnreadBySpace[spaceId] = next;
    await _saveSharedUnreadCounts();
    _notifySharedChanged();
  }

  Future<void> markSharedSpaceRead(String spaceId) async {
    if (!_sharedUnreadBySpace.containsKey(spaceId)) return;
    _sharedUnreadBySpace.remove(spaceId);
    await _saveSharedUnreadCounts();
    _notifySharedChanged();
  }

  Future<List<SharedPendingOperation>> loadSharedPendingOperations(
    String spaceId,
  ) async {
    final prefs = await _localState();
    final raw = prefs.getString(sharedPendingStorageKey(spaceId));
    if (raw == null) return <SharedPendingOperation>[];
    try {
      return (jsonDecode(raw) as List)
          .map(
            (rawOperation) => SharedPendingOperation.fromJson(
              Map<String, dynamic>.from(rawOperation as Map),
            ),
          )
          .where((operation) => operation.entityId.isNotEmpty)
          .toList();
    } catch (_) {
      _unreadableStorageKeys.add(sharedPendingStorageKey(spaceId));
      return <SharedPendingOperation>[];
    }
  }

  Future<void> _saveSharedPendingOperations(
    String spaceId,
    List<SharedPendingOperation> operations,
  ) async {
    final prefs = await _localState();
    final key = sharedPendingStorageKey(spaceId);
    if (operations.isEmpty) {
      await prefs.remove(key);
    } else {
      await prefs.setString(
        key,
        jsonEncode(
          operations.map((operation) => operation.toJson()).toList(),
        ),
      );
    }
  }

  Future<void> _discardSharedChildOperationsForEntry(
    String spaceId,
    String entryId,
  ) async {
    final operations =
        await loadSharedInteractionPendingOperations(spaceId);
    final before = operations.length;
    operations.removeWhere((operation) => operation.entryId == entryId);
    if (operations.length == before) return;
    await _saveSharedInteractionPendingOperations(spaceId, operations);
    await refreshPendingSharedInteractionCount(notify: false);
  }

  String _sharedMediaDeleteRetryStorageKey(String spaceId) {
    final owner = _activeAccountId ?? 'guest';
    return '$_sharedMediaDeleteRetryPrefix${_entityScopeToken(owner)}:$spaceId';
  }

  Future<void> _queueSharedMediaDeleteRetry(
    String spaceId,
    String mediaPath,
  ) async {
    final normalized = mediaPath.trim();
    if (normalized.isEmpty) return;
    final prefs = await _localState();
    final key = _sharedMediaDeleteRetryStorageKey(spaceId);
    final pending = <String>{};
    final raw = prefs.getString(key);
    if (raw != null) {
      try {
        pending.addAll(
          (jsonDecode(raw) as List).map((value) => value.toString()),
        );
      } catch (_) {}
    }
    pending.add(normalized);
    await prefs.setString(key, jsonEncode(pending.toList()));
  }

  Future<void> _flushSharedMediaDeleteRetries() async {
    final cloud = CloudSyncService.instance;
    final ownerId = _activeAccountId;
    if (!cloud.signedIn || ownerId == null || cloud.userId != ownerId) {
      return;
    }

    final prefs = await _localState();
    final prefix =
        '$_sharedMediaDeleteRetryPrefix${_entityScopeToken(ownerId)}:';
    final keys =
        prefs.getKeys().where((key) => key.startsWith(prefix)).toList();

    for (final key in keys) {
      final raw = prefs.getString(key);
      if (raw == null) continue;
      final remaining = <String>[];
      try {
        final paths =
            (jsonDecode(raw) as List).map((value) => value.toString()).toSet();
        for (final path in paths) {
          try {
            await cloud.deleteSharedMedia(path);
          } catch (_) {
            remaining.add(path);
          }
        }
        if (remaining.isEmpty) {
          await prefs.remove(key);
        } else {
          await prefs.setString(key, jsonEncode(remaining));
        }
      } catch (_) {
        // Preserve unreadable retry state instead of silently losing cleanup.
      }
    }
  }

  Future<void> enqueueSharedUpsert({
    required String spaceId,
    required SharedEntry entry,
    DateTime? updatedAt,
  }) async {
    final revision = (updatedAt ?? DateTime.now()).toUtc();
    final operations = await loadSharedPendingOperations(spaceId);
    operations.removeWhere((operation) => operation.entityId == entry.id);
    final queuedPayload = _sharedLocalQueuePayload(entry);
    operations.add(
      SharedPendingOperation(
        action: SharedPendingAction.upsert,
        entityId: entry.id,
        payload: queuedPayload,
        updatedAt: revision,
      ),
    );
    await _saveSharedPendingOperations(spaceId, operations);
    await refreshPendingSharedCount(notify: false);
    final localizedEntry = await _localizeSharedThumbnail(
      entry.copyWith(
        updatedBy: CloudSyncService.instance.userId,
        updatedAt: revision,
      ),
    );
    final cached = List<SharedEntry>.from(
      _sharedAgendaEntriesBySpace[spaceId] ?? const <SharedEntry>[],
    )
      ..removeWhere((cachedEntry) => cachedEntry.id == entry.id)
      ..add(localizedEntry);
    _sharedAgendaEntriesBySpace[spaceId] = cached;
    _rebuildSharedAgendaDayIndex();
    await _cacheSharedAgendaEntries(spaceId, cached);
    _notifySharedChanged();
  }

  Future<void> enqueueSharedDelete({
    required String spaceId,
    required String entityId,
    DateTime? updatedAt,
    String mediaPath = '',
  }) async {
    await cancelSharedMediaUpload(
      spaceId: spaceId,
      entryId: entityId,
    );
    await _discardSharedChildOperationsForEntry(spaceId, entityId);
    final revision = (updatedAt ?? DateTime.now()).toUtc();
    final operations = await loadSharedPendingOperations(spaceId);
    operations.removeWhere((operation) => operation.entityId == entityId);
    operations.add(
      SharedPendingOperation(
        action: SharedPendingAction.delete,
        entityId: entityId,
        updatedAt: revision,
        payload: mediaPath.trim().isEmpty
            ? null
            : {'mediaPath': mediaPath.trim()},
      ),
    );
    await _saveSharedPendingOperations(spaceId, operations);
    await refreshPendingSharedCount(notify: false);
    final cached = List<SharedEntry>.from(
      _sharedAgendaEntriesBySpace[spaceId] ?? const <SharedEntry>[],
    )..removeWhere((entry) => entry.id == entityId);
    _sharedAgendaEntriesBySpace[spaceId] = cached;
    _rebuildSharedAgendaDayIndex();
    await _cacheSharedAgendaEntries(spaceId, cached);
    _notifySharedChanged();
  }

  Future<int> pendingSharedChanges(String spaceId) async =>
      (await loadSharedPendingOperations(spaceId)).length;

  Future<Set<String>> pendingSharedEntityIds(String spaceId) async =>
      (await loadSharedPendingOperations(spaceId))
          .map((operation) => operation.entityId)
          .toSet();

  Future<void> refreshPendingSharedCount({
    bool notify = true,
  }) async {
    final ownerId = _activeAccountId;
    var next = 0;

    if (ownerId != null) {
      final prefs = await _localState();
      final prefix = 'shared_pending_${ownerId}_';
      for (final key in prefs.getKeys().where((key) => key.startsWith(prefix))) {
        final raw = prefs.getString(key);
        if (raw == null) continue;
        try {
          next += (jsonDecode(raw) as List).length;
        } catch (_) {
          // Preserve unreadable queues; only exclude them from the badge.
        }
      }
    }

    if (next == _pendingSharedChangeCount) return;
    _pendingSharedChangeCount = next;
    if (notify) _notifySyncChanged();
  }

  Future<List<SharedInteractionPendingOperation>>
      loadSharedInteractionPendingOperations(String spaceId) async {
    final prefs = await _localState();
    final raw = prefs.getString(sharedInteractionPendingStorageKey(spaceId));
    if (raw == null) return <SharedInteractionPendingOperation>[];
    try {
      return (jsonDecode(raw) as List)
          .map(
            (value) => SharedInteractionPendingOperation.fromJson(
              Map<String, dynamic>.from(value as Map),
            ),
          )
          .where(
            (operation) =>
                operation.id.isNotEmpty &&
                operation.spaceId == spaceId &&
                operation.entryId.isNotEmpty,
          )
          .toList();
    } catch (_) {
      _unreadableStorageKeys.add(sharedInteractionPendingStorageKey(spaceId));
      return <SharedInteractionPendingOperation>[];
    }
  }

  Future<void> _saveSharedInteractionPendingOperations(
    String spaceId,
    List<SharedInteractionPendingOperation> operations,
  ) async {
    final prefs = await _localState();
    final key = sharedInteractionPendingStorageKey(spaceId);
    if (operations.isEmpty) {
      await prefs.remove(key);
    } else {
      await prefs.setString(
        key,
        jsonEncode(
          operations.map((operation) => operation.toJson()).toList(),
        ),
      );
    }
  }

  Future<SharedEntryComment> enqueueSharedComment({
    required String spaceId,
    required String entryId,
    required String authorName,
    required String body,
  }) async {
    final ownerId = _activeAccountId;
    if (ownerId == null) {
      throw StateError('shared_account_required');
    }
    final text = body.trim();
    if (text.isEmpty) {
      throw const FormatException('empty_comment');
    }

    final commentId = const Uuid().v4();
    final now = DateTime.now().toUtc();
    final operations = await loadSharedInteractionPendingOperations(spaceId);
    operations.add(
      SharedInteractionPendingOperation(
        id: const Uuid().v4(),
        type: SharedInteractionPendingType.addComment,
        spaceId: spaceId,
        entryId: entryId,
        payload: {
          'commentId': commentId,
          'authorName': authorName.trim(),
          'body': text,
        },
        createdAt: now,
      ),
    );
    await _saveSharedInteractionPendingOperations(spaceId, operations);
    await refreshPendingSharedInteractionCount(notify: false);
    _notifySharedChanged();

    return SharedEntryComment(
      id: commentId,
      spaceId: spaceId,
      entryId: entryId,
      userId: ownerId,
      authorName: authorName.trim(),
      body: text,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<void> enqueueSharedCommentDelete({
    required String spaceId,
    required String entryId,
    required String commentId,
  }) async {
    final operations = await loadSharedInteractionPendingOperations(spaceId);
    final before = operations.length;
    operations.removeWhere(
      (operation) =>
          operation.type == SharedInteractionPendingType.addComment &&
          operation.payload['commentId']?.toString() == commentId,
    );

    if (operations.length == before) {
      operations.add(
        SharedInteractionPendingOperation(
          id: const Uuid().v4(),
          type: SharedInteractionPendingType.deleteComment,
          spaceId: spaceId,
          entryId: entryId,
          payload: {'commentId': commentId},
          createdAt: DateTime.now().toUtc(),
        ),
      );
    }

    await _saveSharedInteractionPendingOperations(spaceId, operations);
    await refreshPendingSharedInteractionCount(notify: false);
    _notifySharedChanged();
  }

  Future<void> enqueueSharedHeart({
    required String spaceId,
    required String entryId,
    required bool active,
  }) async {
    final operations = await loadSharedInteractionPendingOperations(spaceId);
    operations.removeWhere(
      (operation) =>
          operation.type == SharedInteractionPendingType.setHeart &&
          operation.entryId == entryId,
    );
    operations.add(
      SharedInteractionPendingOperation(
        id: const Uuid().v4(),
        type: SharedInteractionPendingType.setHeart,
        spaceId: spaceId,
        entryId: entryId,
        payload: {'active': active},
        createdAt: DateTime.now().toUtc(),
      ),
    );
    await _saveSharedInteractionPendingOperations(spaceId, operations);
    await refreshPendingSharedInteractionCount(notify: false);
    _notifySharedChanged();
  }

  Future<void> refreshPendingSharedInteractionCount({
    bool notify = true,
  }) async {
    final ownerId = _activeAccountId;
    var next = 0;
    if (ownerId != null) {
      final prefs = await _localState();
      final prefix = 'shared_interactions_pending_${ownerId}_';
      for (final key in prefs.getKeys().where((key) => key.startsWith(prefix))) {
        final raw = prefs.getString(key);
        if (raw == null) continue;
        try {
          next += (jsonDecode(raw) as List).length;
        } catch (_) {}
      }
    }
    if (next == _pendingSharedInteractionCount) return;
    _pendingSharedInteractionCount = next;
    if (notify) _notifySyncChanged();
  }

  Future<void> flushSharedInteractionOperations({
    String? spaceId,
  }) async {
    final cloud = CloudSyncService.instance;
    final ownerId = _activeAccountId;
    if (!cloud.signedIn ||
        ownerId == null ||
        cloud.userId != ownerId ||
        _sharedInteractionFlushRunning) {
      return;
    }

    _sharedInteractionFlushRunning = true;
    final before = _pendingSharedInteractionCount;
    var changed = false;
    try {
      final prefs = await _localState();
      final prefix = 'shared_interactions_pending_${ownerId}_';
      final keys = prefs
          .getKeys()
          .where(
            (key) =>
                key.startsWith(prefix) &&
                (spaceId == null ||
                    key == sharedInteractionPendingStorageKey(spaceId)),
          )
          .toList();

      for (final key in keys) {
        final currentSpaceId = key.substring(prefix.length);
        final operations =
            await loadSharedInteractionPendingOperations(currentSpaceId);

        for (final operation in List<SharedInteractionPendingOperation>.from(
          operations,
        )) {
          try {
            switch (operation.type) {
              case SharedInteractionPendingType.addComment:
                final commentId =
                    operation.payload['commentId']?.toString() ?? operation.id;
                await cloud.addSharedEntryComment(
                  spaceId: currentSpaceId,
                  entryId: operation.entryId,
                  authorName:
                      operation.payload['authorName']?.toString() ?? '',
                  body: operation.payload['body']?.toString() ?? '',
                  commentId: commentId,
                );
                try {
                  await cloud.sendSharedPush(
                    spaceId: currentSpaceId,
                    eventId: 'comment:$commentId',
                    action: 'comment',
                    entityId: operation.entryId,
                  );
                } catch (_) {}
                break;
              case SharedInteractionPendingType.deleteComment:
                final commentId =
                    operation.payload['commentId']?.toString() ?? '';
                if (commentId.isNotEmpty) {
                  await cloud.deleteSharedEntryComment(commentId);
                }
                break;
              case SharedInteractionPendingType.setHeart:
                final active = operation.payload['active'] == true;
                await cloud.setSharedHeart(
                  spaceId: currentSpaceId,
                  entryId: operation.entryId,
                  active: active,
                );
                if (active) {
                  try {
                    await cloud.sendSharedPush(
                      spaceId: currentSpaceId,
                      eventId: 'reaction:${operation.id}',
                      action: 'reaction',
                      entityId: operation.entryId,
                    );
                  } catch (_) {}
                }
                break;
            }

            final latest =
                await loadSharedInteractionPendingOperations(currentSpaceId);
            latest.removeWhere((candidate) => candidate.id == operation.id);
            await _saveSharedInteractionPendingOperations(
              currentSpaceId,
              latest,
            );
            changed = true;
          } catch (error) {
            _recordSharedSyncError(error);
            // Keep the operation queued for the next resume/periodic sync.
          }
        }
      }
    } finally {
      _sharedInteractionFlushRunning = false;
      await refreshPendingSharedInteractionCount(notify: false);
      if (changed || before != _pendingSharedInteractionCount) {
        _notifySyncChanged();
      }
    }
  }

  Future<SharedMediaPendingUpload> _localizeSharedMediaUpload(
    SharedMediaPendingUpload upload,
  ) async {
    var mediaAssetId = upload.mediaAssetId;
    var thumbnailAssetId = upload.thumbnailAssetId;

    if (mediaAssetId.isEmpty && upload.imageBase64.isNotEmpty) {
      mediaAssetId =
          await MediaAssetStore.instance.importBase64(upload.imageBase64) ?? '';
    }
    if (thumbnailAssetId.isEmpty && upload.thumbnailBase64.isNotEmpty) {
      thumbnailAssetId = await MediaAssetStore.instance
              .importBase64(upload.thumbnailBase64) ??
          '';
    }

    if (mediaAssetId == upload.mediaAssetId &&
        thumbnailAssetId == upload.thumbnailAssetId) {
      return upload;
    }

    return SharedMediaPendingUpload(
      id: upload.id,
      spaceId: upload.spaceId,
      entryId: upload.entryId,
      title: upload.title,
      note: upload.note,
      date: upload.date,
      mediaAssetId: mediaAssetId,
      thumbnailAssetId: thumbnailAssetId,
      membersCanEdit: upload.membersCanEdit,
      editOwnerId: upload.editOwnerId,
      imageBase64: upload.imageBase64,
      thumbnailBase64: upload.thumbnailBase64,
      oldMediaPath: upload.oldMediaPath,
      createdAt: upload.createdAt,
    );
  }

  Future<Uint8List?> _sharedMediaUploadBytes(
    SharedMediaPendingUpload upload, {
    required bool thumbnail,
  }) async {
    final assetId =
        thumbnail ? upload.thumbnailAssetId : upload.mediaAssetId;
    if (assetId.isNotEmpty) {
      final stored = await MediaAssetStore.instance.read(assetId);
      if (stored != null) return stored;
    }

    final legacy =
        thumbnail ? upload.thumbnailBase64 : upload.imageBase64;
    if (legacy.isEmpty) return null;
    try {
      return base64Decode(legacy);
    } catch (_) {
      return null;
    }
  }

  Future<List<SharedMediaPendingUpload>> loadSharedMediaPendingUploads(
    String spaceId,
  ) async {
    final prefs = await _localState();
    final raw = prefs.getString(sharedMediaPendingStorageKey(spaceId));
    if (raw == null) return <SharedMediaPendingUpload>[];

    try {
      final decoded = (jsonDecode(raw) as List)
          .map(
            (value) => SharedMediaPendingUpload.fromJson(
              Map<String, dynamic>.from(value as Map),
            ),
          )
          .where(
            (upload) =>
                upload.id.isNotEmpty &&
                upload.spaceId == spaceId &&
                upload.entryId.isNotEmpty &&
                upload.hasFullMedia,
          )
          .toList();

      final localized = <SharedMediaPendingUpload>[];
      var changed = false;
      for (final upload in decoded) {
        final next = await _localizeSharedMediaUpload(upload);
        localized.add(next);
        changed = changed ||
            next.mediaAssetId != upload.mediaAssetId ||
            next.thumbnailAssetId != upload.thumbnailAssetId;
      }
      if (changed) {
        await _saveSharedMediaPendingUploads(spaceId, localized);
      }
      return localized;
    } catch (_) {
      _unreadableStorageKeys.add(sharedMediaPendingStorageKey(spaceId));
      return <SharedMediaPendingUpload>[];
    }
  }

  Future<void> _saveSharedMediaPendingUploads(
    String spaceId,
    List<SharedMediaPendingUpload> uploads,
  ) async {
    final prefs = await _localState();
    final key = sharedMediaPendingStorageKey(spaceId);
    if (uploads.isEmpty) {
      await prefs.remove(key);
    } else {
      await prefs.setString(
        key,
        jsonEncode(uploads.map((upload) => upload.toJson()).toList()),
      );
    }
  }

  Future<void> cancelSharedMediaUpload({
    required String spaceId,
    required String entryId,
  }) async {
    final uploads = await loadSharedMediaPendingUploads(spaceId);
    final before = uploads.length;
    uploads.removeWhere((upload) => upload.entryId == entryId);
    if (uploads.length == before) return;
    await _saveSharedMediaPendingUploads(spaceId, uploads);
    await refreshPendingSharedMediaCount(notify: false);
    _notifySharedChanged();
  }

  Future<void> enqueueSharedMediaUpload(
    SharedMediaPendingUpload upload,
  ) async {
    final localizedUpload = await _localizeSharedMediaUpload(upload);
    final uploads =
        await loadSharedMediaPendingUploads(localizedUpload.spaceId);
    uploads.removeWhere(
      (candidate) => candidate.entryId == localizedUpload.entryId,
    );
    uploads.add(localizedUpload);
    await _saveSharedMediaPendingUploads(localizedUpload.spaceId, uploads);
    await refreshPendingSharedMediaCount(notify: false);
    _notifySharedChanged();
  }

  Future<void> refreshPendingSharedMediaCount({
    bool notify = true,
  }) async {
    final ownerId = _activeAccountId;
    var next = 0;
    if (ownerId != null) {
      final prefs = await _localState();
      final prefix = 'shared_media_pending_${ownerId}_';
      for (final key in prefs.getKeys().where((key) => key.startsWith(prefix))) {
        final raw = prefs.getString(key);
        if (raw == null) continue;
        try {
          next += (jsonDecode(raw) as List).length;
        } catch (_) {}
      }
    }
    if (next == _pendingSharedMediaCount) return;
    _pendingSharedMediaCount = next;
    if (notify) _notifySyncChanged();
  }

  Future<void> flushSharedMediaUploads({
    String? spaceId,
  }) async {
    final cloud = CloudSyncService.instance;
    final ownerId = _activeAccountId;
    if (!cloud.signedIn ||
        ownerId == null ||
        cloud.userId != ownerId ||
        _sharedMediaFlushRunning) {
      return;
    }

    _sharedMediaFlushRunning = true;
    final before = _pendingSharedMediaCount;
    var changed = false;
    try {
      final prefs = await _localState();
      final prefix = 'shared_media_pending_${ownerId}_';
      final keys = prefs
          .getKeys()
          .where(
            (key) =>
                key.startsWith(prefix) &&
                (spaceId == null ||
                    key == sharedMediaPendingStorageKey(spaceId)),
          )
          .toList();

      for (final key in keys) {
        final currentSpaceId = key.substring(prefix.length);
        final uploads = await loadSharedMediaPendingUploads(currentSpaceId);

        for (final upload in List<SharedMediaPendingUpload>.from(uploads)) {
          try {
            final mediaBytes = await _sharedMediaUploadBytes(
              upload,
              thumbnail: false,
            );
            if (mediaBytes == null || mediaBytes.isEmpty) {
              throw StateError('shared_media_missing');
            }
            final thumbnailBytes = await _sharedMediaUploadBytes(
              upload,
              thumbnail: true,
            );

            final mediaPath = await cloud.uploadSharedMedia(
              spaceId: currentSpaceId,
              entryId: upload.entryId,
              bytes: mediaBytes,
            );
            final remoteCacheId =
                MediaAssetStore.instance.namedAssetId('remote', mediaPath);
            await MediaAssetStore.instance.putNamed(
              remoteCacheId,
              mediaBytes,
            );

            final entry = SharedEntry(
              id: upload.entryId,
              type: SharedEntryType.photo,
              title: upload.title,
              note: upload.note,
              date: upload.date,
              createdAt: upload.createdAt,
              mediaPath: mediaPath,
              mediaThumbnailBase64: thumbnailBytes == null
                  ? ''
                  : base64Encode(thumbnailBytes),
              mediaThumbnailAssetId: upload.thumbnailAssetId,
              membersCanEdit: upload.membersCanEdit,
              editOwnerId: upload.editOwnerId,
            );
            await enqueueSharedUpsert(
              spaceId: currentSpaceId,
              entry: entry,
            );

            final latest = await loadSharedMediaPendingUploads(currentSpaceId);
            latest.removeWhere((candidate) => candidate.id == upload.id);
            await _saveSharedMediaPendingUploads(currentSpaceId, latest);
            changed = true;

            await flushSharedPendingOperations(spaceId: currentSpaceId);
            final stillPending =
                await pendingSharedEntityIds(currentSpaceId);
            if (!stillPending.contains(upload.entryId) &&
                upload.oldMediaPath.isNotEmpty &&
                upload.oldMediaPath != mediaPath) {
              try {
                await cloud.deleteSharedMedia(upload.oldMediaPath);
              } catch (_) {
                await _queueSharedMediaDeleteRetry(
                  currentSpaceId,
                  upload.oldMediaPath,
                );
              }
            }
          } catch (error) {
            _recordSharedSyncError(error);
            // Keep compressed bytes locally and retry automatically later.
          }
        }
      }
    } finally {
      _sharedMediaFlushRunning = false;
      await refreshPendingSharedMediaCount(notify: false);
      if (changed || before != _pendingSharedMediaCount) {
        _notifySyncChanged();
      }
    }
  }

  void resetSharedConflictCount() {
    if (_sharedConflictCount == 0) return;
    _sharedConflictCount = 0;
    _notifySyncChanged();
  }

  Future<void> flushSharedPendingOperations({
    String? spaceId,
  }) async {
    final cloud = CloudSyncService.instance;
    final ownerId = _activeAccountId;
    if (!cloud.signedIn ||
        ownerId == null ||
        cloud.userId != ownerId ||
        _sharedFlushRunning) {
      return;
    }

    _sharedFlushRunning = true;
    var stateChanged = false;
    final pendingBefore = _pendingSharedChangeCount;
    try {
      final prefs = await _localState();
      final prefix = 'shared_pending_${ownerId}_';
      final keys = prefs
          .getKeys()
          .where(
            (key) =>
                key.startsWith(prefix) &&
                (spaceId == null || key == sharedPendingStorageKey(spaceId)),
          )
          .toList();

      for (final key in keys) {
        final currentSpaceId = key.substring(prefix.length);
        final raw = prefs.getString(key);
        if (raw == null) continue;

        List<SharedPendingOperation> snapshot;
        try {
          snapshot = (jsonDecode(raw) as List)
              .map(
                (rawOperation) => SharedPendingOperation.fromJson(
                  Map<String, dynamic>.from(rawOperation as Map),
                ),
              )
              .where((operation) => operation.entityId.isNotEmpty)
              .toList();
        } catch (_) {
          continue;
        }

        Future<void> removeExactOperation(
          SharedPendingOperation operation,
        ) async {
          final latestRaw = prefs.getString(key);
          if (latestRaw == null) return;
          try {
            final latest = (jsonDecode(latestRaw) as List)
                .map(
                  (rawOperation) => SharedPendingOperation.fromJson(
                    Map<String, dynamic>.from(rawOperation as Map),
                  ),
                )
                .toList();
            latest.removeWhere(
              (candidate) =>
                  candidate.entityId == operation.entityId &&
                  candidate.action == operation.action &&
                  candidate.updatedAt.toUtc() ==
                      operation.updatedAt.toUtc(),
            );
            if (latest.isEmpty) {
              await prefs.remove(key);
            } else {
              await prefs.setString(
                key,
                jsonEncode(
                  latest.map((candidate) => candidate.toJson()).toList(),
                ),
              );
            }
          } catch (_) {
            // Preserve a queue we cannot safely parse.
          }
        }

        for (final operation in snapshot) {
          try {
            if (operation.action == SharedPendingAction.delete) {
              await cloud.deleteSharedRecord(
                spaceId: currentSpaceId,
                entityType: 'shared_entry',
                entityId: operation.entityId,
                updatedAt: operation.updatedAt,
              );
              final mediaPath =
                  operation.payload?['mediaPath']?.toString().trim() ?? '';
              if (mediaPath.isNotEmpty) {
                try {
                  await cloud.deleteSharedMedia(mediaPath);
                } catch (_) {
                  // The tombstone remains authoritative, while the exact
                  // object path is retained for a later cleanup retry.
                  await _queueSharedMediaDeleteRetry(
                    currentSpaceId,
                    mediaPath,
                  );
                }
              }
            } else if (operation.payload != null) {
              final portablePayload =
                  await _materializeSharedQueuePayload(
                operation.payload!,
              );
              await cloud.upsertSharedRecord(
                spaceId: currentSpaceId,
                entityType: 'shared_entry',
                entityId: operation.entityId,
                payload: portablePayload,
                updatedAt: operation.updatedAt,
              );
            } else {
              continue;
            }

            if (cloud.userId != ownerId || _activeAccountId != ownerId) {
              return;
            }

            await removeExactOperation(operation);

            try {
              final eventId = [
                currentSpaceId,
                operation.entityId,
                operation.updatedAt.toUtc().toIso8601String(),
                operation.action.name,
              ].join(':');
              var pushAction = operation.action.name;
              final type = operation.payload?['type']?.toString();
              if (operation.action == SharedPendingAction.upsert) {
                if (type == SharedEntryType.photo.name) {
                  pushAction = 'photo';
                } else if (type == SharedEntryType.sketch.name) {
                  pushAction = 'sketch';
                }
              }
              await cloud.sendSharedPush(
                spaceId: currentSpaceId,
                eventId: eventId,
                action: pushAction,
                entityId: operation.entityId,
              );
            } catch (_) {
              // Push is best-effort and must never requeue a synced change.
            }

            _lastSharedSyncAt = DateTime.now();
            stateChanged = true;
          } catch (error) {
            if (error is StateError &&
                error.message == 'remote_record_is_newer') {
              await removeExactOperation(operation);
              _sharedConflictCount++;
              _lastSharedSyncAt = DateTime.now();
              stateChanged = true;
            } else {
              _recordSharedSyncError(error);
            }
            // Network and permission errors stay queued for a later retry.
          }
        }
      }
    } finally {
      _sharedFlushRunning = false;
      await refreshPendingSharedCount(notify: false);
      if (stateChanged || pendingBefore != _pendingSharedChangeCount) {
        _notifySyncChanged();
      }
    }
  }
  int get pendingCloudChanges => _syncQueue.length;

  Future<void> addInboxEntry(String text, {
    Cap0160TagEditGuard? scopeGuard,
  }) async {
    if (scopeGuard != null && !scopeGuard.isCurrent) {
      throw const Cap0160ScopeChanged();
    }
    final value = text.trim();
    if (value.isEmpty) return;
    if (_unreadableStorageKeys.contains(_inboxKey)) {
      throw StateError('inbox_storage_unavailable');
    }
    final entry = InboxEntry(
      id: const Uuid().v4(),
      text: value,
      createdAt: DateTime.now(),
    );
    inbox.insert(0, entry);

    void rollbackRejectedEntry() {
      // Remove only this exact optimistic projection, not a row loaded by
      // an account transition or subsequently modified by another action.
      final index = inbox.indexWhere((candidate) => identical(candidate, entry));
      if (index >= 0) {
        inbox.removeAt(index);
        _notifyInboxChanged();
      }
    }

    try {
      await _persistEntityMutation(
        type: 'inbox',
        id: entry.id,
        payload: entry.toJson(),
        scopeGuard: scopeGuard,
        onScopeRejected: rollbackRejectedEntry,
        onMutationFailed:
            scopeGuard == null ? null : rollbackRejectedEntry,
      );
    } catch (_) {
      rollbackRejectedEntry();
      rethrow;
    }
    if (scopeGuard == null || scopeGuard.isCurrent) {
      _notifyInboxChanged();
    }
  }

  Future<void> deleteInboxEntry(String id) async {
    await moveInboxToTrash(id);
  }

  Future<void> toggleInboxPinned(String id) async {
    final index = inbox.indexWhere((e) => e.id == id);
    if (index < 0) return;
    inbox[index] = inbox[index].copyWith(pinned: !inbox[index].pinned);
    await _persistEntityMutation(
      type: 'inbox',
      id: inbox[index].id,
      payload: inbox[index].toJson(),
    );
    _notifyInboxChanged();
  }

  Future<void> toggleItemPinned(String id) async {
    final index = items.indexWhere((e) => e.id == id);
    if (index < 0) return;
    items[index] = items[index].copyWith(pinned: !items[index].pinned);
    _invalidateDayIndex();
    await _persistEntityMutation(
      type: 'item',
      id: items[index].id,
      payload: items[index].toJson(),
    );
    _notifyAgendaChanged();
  }

  Future<void> setPin(String pin) async {
    final normalized = pin.trim();
    final validPin = RegExp(r'^\d{4,8}$').hasMatch(normalized);
    if (!validPin) {
      throw const FormatException('pin_invalid_format');
    }
    final saltBytes = List<int>.generate(
      16,
      (_) => Random.secure().nextInt(256),
    );
    final salt = base64UrlEncode(saltBytes);
    final hash = _derivePinHash(normalized, salt);
    await savePreferences(
      preferences.copyWith(
        pinSalt: salt,
        pinHash: hash,
        privacyLockEnabled: true,
      ),
    );
  }

  bool verifyPin(String pin) {
    final salt = preferences.pinSalt;
    final expected = preferences.pinHash;
    if (salt == null || expected == null) return false;
    return _derivePinHash(pin.trim(), salt) == expected;
  }

  Future<void> savePreferences(AgendaPreferences value) async {
    preferences = value;
    NotificationService.instance.configureLocalization(
      notificationLocalizationForPreference(preferences.appLanguage),
    );
    unawaited(HomeWidgetBridge.instance.sync(this));

    // Preferences drive shell-level navigation (including onboarding and the
    // preferred start surface). Publish the in-memory state immediately so UI
    // transitions never wait for local persistence or cloud queue work.
    _notifyShellChanged();
    _notifySettingsChanged();

    final prefs = await _localState();
    if (!_unreadableStorageKeys.contains(_preferencesKey)) {
      await prefs.setString(
        _preferencesKey,
        jsonEncode(preferences.toJson()),
      );
    }
    await prefs.setString(
      _privacyGuardKey,
      jsonEncode(_privacyGuardPayload()),
    );
    await _queuePreferencesSync();
  }

  Future<void> resetPreferences() async {
    await savePreferences(const AgendaPreferences());
    await WeeklyReviewReminders.reconcile(this);
  }

  Future<void> applyPersonalizationPreset(
    PersonalizationPreset preset,
  ) async {
    await savePreferences(
      preferences.applyPersonalizationPreset(preset),
    );
  }

  Future<void> setModuleEnabled(
    AppModule module,
    bool enabled,
  ) async {
    await savePreferences(
      preferences.withModuleEnabled(module, enabled),
    );
  }

  Future<void> addHabit(String name) async {
    final value = name.trim();
    if (value.isEmpty) return;
    final habit = HabitDefinition(
      id: const Uuid().v4(),
      name: value,
    );
    habits.add(habit);
    await _persistEntityMutation(
      type: 'habit',
      id: habit.id,
      payload: habit.toJson(),
    );
    _notifyPlanningChanged();
  }

  Future<void> removeHabit(String id) async {
    await moveHabitToTrash(id);
  }

  Future<void> toggleHabit(DateTime date, String habitId) async {
    final current = journal(date);
    final completed = [...current.completedHabitIds];
    if (completed.contains(habitId)) {
      completed.remove(habitId);
    } else {
      completed.add(habitId);
    }
    final key = dateKey(date);
    final updated = current.copyWith(completedHabitIds: completed);
    journals[key] = updated;
    await _persistEntityMutation(
      type: 'journal',
      id: key,
      payload: updated.toLocalJson(),
    );
    _notifyJournalChanged();
  }

  MonthlyData month(int year, int month) => months[monthKey(year, month)] ?? const MonthlyData();

  Future<void> saveMonth(int year, int month, MonthlyData value) async {
    final key = monthKey(year, month);
    months[key] = value;
    await _persistEntityMutation(
      type: 'month',
      id: key,
      payload: value.toJson(),
    );
    _notifyPlanningChanged();
  }

  WeekData week(DateTime anyDay) {
    final monday = mondayOf(anyDay);
    return weeks[dateKey(monday)] ?? const WeekData();
  }

  Future<void> saveWeek(DateTime anyDay, WeekData value) async {
    final monday = mondayOf(anyDay);
    final key = dateKey(monday);
    weeks[key] = value;
    await _persistEntityMutation(
      type: 'week',
      id: key,
      payload: value.toJson(),
    );
    _notifyPlanningChanged();
  }

  static bool sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static String dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String monthKey(int y, int m) => '$y-${m.toString().padLeft(2, '0')}';

  @override
  void dispose() {
    _mediaMaintenanceTimer?.cancel();
    _cloudSyncTimer?.cancel();
    _syncDebounceTimer?.cancel();
    _unifiedRealtimeDebounce?.cancel();
    _deferredCloudSyncTimer?.cancel();
    for (final timer in _sharedNotificationFallbackTimers.values) {
      timer.cancel();
    }
    _sharedNotificationFallbackTimers.clear();
    for (final spaceId in _unifiedRealtimeSpaceIds.toList()) {
      unawaited(
        CloudSyncService.instance.unsubscribeSharedSpace(
          spaceId: spaceId,
          listenerKey: 'unified-agenda',
        ),
      );
    }
    _unifiedRealtimeSpaceIds.clear();
    shellRevision.dispose();
    syncRevision.dispose();
    signals.dispose();
    super.dispose();
  }
}
