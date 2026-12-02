part of 'player_screen.dart';

// setState is @protected: the analyzer wants it only inside State
// subclasses, but these methods are a mechanical move out of
// _PlayerScreenState (Dart has no partial classes). Same library, same
// instance, identical runtime behaviour — file-scoped ignore only.
// ignore_for_file: invalid_use_of_protected_member

extension _PlayerScreenStatePlaybackEngine on _PlayerScreenState {
  void _onControllerError(dynamic err) {
    if (!mounted) return;
    final errorMsg = err.toString();
    final lower = errorMsg.toLowerCase();

    // 1. Subtitle track loading errors - non-fatal, notify user briefly without interrupting playback
    if (lower.contains('can not open external file') ||
        lower.contains('subtitle') ||
        lower.contains('sub-add') ||
        lower.contains('.srt') ||
        lower.contains('.vtt') ||
        lower.contains('.ass')) {
      AppLog.d('[PlayerScreen] Ignored non-fatal subtitle warning: $errorMsg');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(PlaybackBrain.easyErrorMessage(errorMsg)),
            duration: const Duration(seconds: 3),
          ),
        );
      }
      return;
    }

    // 2. Ignore non-fatal MPV/FFmpeg network and demuxer warnings (e.g. "tcp: ffurl_read returned 0xffffff99")
    if (PlayerSettings.isNonFatalError(err)) {
      AppLog.d('[PlayerScreen] Ignored non-fatal player warning: $errorMsg');
      return;
    }

    // 3. Active playback protection:
    // Only routine non-fatal hiccups during ongoing playback (where media has actively loaded and progressed)
    // should be suppressed. Startup errors where media has not loaded must trigger error handling.
    //
    // The signal is REAL progress, not "position > 0 and duration > 0": a
    // garbage container reported a plausible duration while decoding exactly
    // one green frame, and that was enough to suppress every fatal error on
    // the stream (2026-11-09 audit).
    final bool hasActivelyProgressed =
        PlaybackDurationGuard.hasRealProgress(_lastProgressPosition) &&
        (_isPlaying || _player.state.playing);

    final bool isFatalOpenFailure =
        lower.contains('failed to open') ||
        lower.contains('cannot open') ||
        lower.contains('could not open') ||
        lower.contains('failed to recognize file format') ||
        lower.contains('unsupported file format') ||
        lower.contains('server returned 4') ||
        lower.contains('server returned 5') ||
        lower.contains('failed to resolve') ||
        lower.contains('no such host');

    // Slow-net guard: transient network blips (timeout / reset / EOF) during
    // ACTIVE playback with buffer headroom must not trigger a source switch —
    // mpv's cache keeps playing while the demuxer retries. Only switch when
    // the blip comes with zero buffer headroom (true death).
    final bool isTransientNetBlip =
        lower.contains('timed out') ||
        lower.contains('timeout') ||
        lower.contains('connection reset') ||
        lower.contains('connection closed') ||
        lower.contains('averror_eof') ||
        lower.contains('end of file');
    final bufferHeadroom =
        (_buffered?.inMilliseconds ?? 0) -
        _player.state.position.inMilliseconds;

    if (hasActivelyProgressed &&
        (!isFatalOpenFailure ||
            (isTransientNetBlip && bufferHeadroom > 3000))) {
      AppLog.d(
        '[PlayerScreen WARNING] Ignored player warning during active playback: $errorMsg',
      );
      return;
    }

    // 4. Critical error on dead stream — try silent failover FIRST if a
    // ranked backup chain exists; fall back to source picker when exhausted.
    AppLog.d(
      '[PlayerScreen ERROR] Critical player error on dead stream: $errorMsg',
    );

    // A switch already owns recovery. Errors from the media being replaced
    // arrive here after `_currentSource` was reassigned, so poisoning the
    // chain now would kill the source we just opened (and queue a pointless
    // extra hop). The switch's own guards re-arm on the new source.
    if (_failoverInProgress) {
      AppLog.d('[Failover] ignoring error from replaced media: $errorMsg');
      return;
    }

    // F1: poison the chain first, then let the gate pick the replacement.
    _playGate.markDead(_currentSource);
    if (_failoverChain
            .where(
              (s) => !_failedFingerprints.contains(SourceRanker.fingerprint(s)),
            )
            .isNotEmpty &&
        PlayerSettings.autoFailover.value) {
      _attemptSilentFailover(
        reason:
            'error: ${errorMsg.substring(0, errorMsg.length > 60 ? 60 : errorMsg.length)}',
      );
      return;
    }

    if (_sourcesPanelAvailable) {
      _openSourcesPanelWithError(
        '${PlaybackBrain.easyErrorMessage(errorMsg)} Please pick another source below.',
      );
      return;
    }

    setState(() {
      _isLoading = false;
      _statusMessage = PlaybackBrain.easyErrorMessage(errorMsg);
    });
  }

  void _applyVolume(double vol, {bool showHud = false, bool persist = true}) {
    final clamped = ((vol * 100).round() / 100.0).clamp(
      0.0,
      PlayerVolumeControl.maxVolume,
    );
    setState(() {
      _volume = clamped;
      _isMuted = clamped == 0;
      if (showHud) _showVolumeHud = true;
    });

    if (showHud) {
      _volumeHudTimer?.cancel();
      _volumeHudTimer = Timer(const Duration(milliseconds: 1300), () {
        if (mounted) setState(() => _showVolumeHud = false);
      });
    }

    _player.setVolume(clamped * 100.0);
    // v1.1.9: remember last non-zero volume for next open (fire-and-forget).
    if (persist && clamped > 0) {
      unawaited(PlayerSettings.setLastVolume(clamped));
    }
  }

  void _toggleMute({bool showHud = false}) {
    if (_volume > 0 && !_isMuted) {
      _lastVolumeBeforeMute = _volume;
      setState(() {
        _isMuted = true;
        if (showHud) _showVolumeHud = true;
      });
      _player.setVolume(0.0);
    } else {
      final restore = _lastVolumeBeforeMute > 0 ? _lastVolumeBeforeMute : 1.0;
      setState(() {
        _volume = restore;
        _isMuted = false;
        if (showHud) _showVolumeHud = true;
      });
      _player.setVolume(restore * 100.0);
    }

    if (showHud) {
      _volumeHudTimer?.cancel();
      _volumeHudTimer = Timer(const Duration(milliseconds: 1300), () {
        if (mounted) setState(() => _showVolumeHud = false);
      });
    }
  }

  void _togglePlayPause() {
    // v1.2.0-T2.8: guest follows host — local toggle locked with easy note.
    if (_partyGuestLocked) {
      _partyToast('Host controls play. You control sound + chat.');
      return;
    }
    _player.playOrPause();
    // v1.2.0-T2.8: host action → immediate broadcast (no 500ms wait).
    if (PartySession.instance.inParty) {
      unawaited(
        _partySession?.sendAction(_player.state.playing ? 'pause' : 'play'),
      );
    }
    _startHideControlsTimer();
  }

  void _seekRelative(Duration offset) {
    // v1.2.0-T2.8: guest seek locked — host seeks, guest auto-follows.
    if (_partyGuestLocked) {
      _partyToast('Host controls play. You control sound + chat.');
      return;
    }
    final cur = _player.state.position;
    final dur = _player.state.duration;
    final target = cur + offset;
    final clamped = target < Duration.zero
        ? Duration.zero
        : (dur > Duration.zero && target > dur ? dur : target);
    _onUserSeek(clamped);
    _player.seek(clamped);
    // v1.2.0-T2.8: host seek → immediate broadcast so guests jump together.
    if (PartySession.instance.inParty) {
      unawaited(
        _partySession?.sendAction('seek', positionMs: clamped.inMilliseconds),
      );
    }
    _startHideControlsTimer();
  }

  void _toggleEpisodesPanel() {
    // Movies have no episode list — the same control opens Sources instead.
    if (widget.detail?.videos.isNotEmpty != true) {
      _toggleSourcesPanel();
      return;
    }
    setState(() {
      _showEpisodesPanel = !_showEpisodesPanel;
      if (_showEpisodesPanel) {
        _showSourcesPanel = false;
        _activeMenu = null;
        _showSubSyncBar = false;
        _showTextSyncOverlay = false;
        _showControls = true;
      }
    });
  }

  /// True when a source picker can actually offer alternatives: an episode
  /// list, verified backups, or a detail payload the panel can re-scrape.
  bool get _sourcesPanelAvailable =>
      widget.detail != null ||
      _failoverChain.isNotEmpty ||
      (widget.failoverSources?.isNotEmpty ?? false);

  /// Movies arrive without a Video; the panel still needs one for ids/titles.
  Video get _sourcesPanelEpisode {
    final ep = _currentEpisode;
    if (ep != null) return ep;
    return Video(
      id: widget.detail?.id ?? widget.title,
      title: widget.detail?.name ?? _currentTitle,
    );
  }

  void _toggleSourcesPanel() {
    setState(() {
      _showSourcesPanel = !_showSourcesPanel;
      if (_showSourcesPanel) {
        _sourcesEpisode = _sourcesPanelEpisode;
        _showEpisodesPanel = false;
        _activeMenu = null;
        _showSubSyncBar = false;
        _showTextSyncOverlay = false;
        _showControls = true;
      }
    });
  }

  /// Player-held sources for the panel's instant paint — only when the panel
  /// targets the episode that is actually playing (a newly picked episode has
  /// its own unknown list and must scrape).
  List<StreamSource>? get _sourcesSeed {
    final target = _sourcesEpisode;
    final current = _currentEpisode;
    if (target != null &&
        current != null &&
        (target.season != current.season ||
            target.episode != current.episode)) {
      return null;
    }
    final seed = _failoverChain.isNotEmpty
        ? [_currentSource, ..._failoverChain]
        : widget.failoverSources;
    final episode = target ?? current;
    return seed?.where((s) => _relevantForEpisode(s, episode)).toList();
  }

  /// True when [source] plausibly belongs to [episode] of this title.
  /// Missing metadata never disqualifies a source; a conflicting year or
  /// SxxEyy does.
  bool _relevantForEpisode(StreamSource source, Video? episode) {
    final detail = widget.detail;
    return StreamRelevance.isRelevant(
      source: source,
      title: detail?.name ?? widget.title,
      year: int.tryParse(detail?.year ?? ''),
      season: episode?.season,
      episode: episode?.episode,
    );
  }

  /// Rebuild the ranked backups for a new episode: the old chain still
  /// points at the previous episode's files, which is how S1E2 ended up
  /// offering S01E01 links in the picker.
  void _rebuildFailoverChain(Video? episode) {
    final all = widget.failoverSources;
    if (all == null || all.isEmpty) return;
    final primaryFp = SourceRanker.fingerprint(_currentSource);
    final candidates = all
        .where((s) => SourceRanker.fingerprint(s) != primaryFp)
        .where((s) => _relevantForEpisode(s, episode))
        .toList();
    _failoverChain = SourceRanker.buildFailoverChain(
      candidates,
      RankerContext(failedThisSession: _failedFingerprints),
    );
    AppLog.d(
      '[Failover] chain rebuilt for '
      'S${episode?.season ?? 1}E${episode?.episode ?? 1}: '
      '${_failoverChain.length} backups',
    );
  }

  void _openSourcesPanelWithError(String? message) {
    setState(() {
      _isLoading = false;
      _showSourcesPanel = true;
      _sourcesEpisode = _sourcesPanelEpisode;
      _sourcesErrorMessage = message;
    });
  }

  void _onEpisodeChosen(Video episode) {
    setState(() {
      _showEpisodesPanel = false;
      _showSourcesPanel = true;
      _sourcesEpisode = episode;
      _sourcesErrorMessage = null;
      _activeMenu = null;
      _showControls = true;
    });
  }

  void _onBackToEpisodes() {
    setState(() {
      _showSourcesPanel = false;
      _showEpisodesPanel = true;
      _sourcesErrorMessage = null;
    });
  }

  void _playNewSource(StreamSource newSource, Video episode) {
    setState(() {
      _showSourcesPanel = false;
      _showEpisodesPanel = false;
      _sourcesErrorMessage = null;
    });
    _switchStream(newSource, episode);
  }

  void _switchStream(StreamSource newSource, Video newEpisode) async {
    _progressSaveTimer?.cancel();
    _savePlaybackProgress();

    // F1: a new episode is fresh media — dead sources and the switch cap
    // from the previous one must not follow the user into the next one.
    if (newEpisode.id != _currentEpisode?.id ||
        newEpisode.episode != _currentEpisode?.episode ||
        newEpisode.season != _currentEpisode?.season) {
      _playGate.reset();
    }

    final prevVariant = _currentSubtitleVariant;
    final wasSubEnabled = _isSubtitleEnabled;

    setState(() {
      _currentSource = newSource;
      _currentEpisode = newEpisode;
      final showName = widget.detail?.name ?? widget.title;
      final epNum = newEpisode.episode ?? 1;
      final sNum = newEpisode.season ?? 1;
      _currentTitle = '$showName - S${sNum}E$epNum ${newEpisode.title}';
      _isLoading = true;
      _statusMessage =
          'Buffering S$sNum:E$epNum - ${newEpisode.title.isNotEmpty ? newEpisode.title : "Episode $epNum"}...';
      _showEpisodesPanel = false;
      _showSourcesPanel = false;
      _activeMenu = null;
      _showSubSyncBar = false;
      _showTextSyncOverlay = false;
      _showSkipButton = false;
      _activeSkipSegment = null;
      _skipSegments = [];
      _subtitleGroups = [];
      _currentSubtitlePath = null;
      _currentCues = [];
      _currentSubtitleVariant = prevVariant;
      _isSubtitleEnabled = wasSubEnabled;
    });

    // Cleanup previous torrent engine if was P2P
    TorrentStreamService().cleanup();

    _rebuildFailoverChain(newEpisode);
    _initStream();

    // Episode changed via panel — re-arm the gated prefetch for THIS
    // episode's successor (fires at 25%/3min into the new episode).
    _prefetchStarted = false;
  }

  void _fetchSkipSegments() async {
    try {
      final detail = widget.detail;
      final showName = widget.detail?.name ?? widget.title;
      final skipData = await SkipSegmentsService.instance.fetchSkipSegments(
        tmdbId: detail?.tmdbId,
        imdbId: (detail != null && detail.id.startsWith('tt'))
            ? detail.id
            : null,
        title: showName,
        year: int.tryParse(detail?.year ?? ''),
        type: detail?.type ?? (_currentEpisode != null ? 'tv' : 'movie'),
        season: _currentEpisode?.season,
        episode: _currentEpisode?.episode,
        durationMs:
            PlaybackDurationGuard.trusted(
              _player.state.duration,
              reference: _runtimeReference,
            )?.inMilliseconds ??
            0,
      );

      if (skipData != null && mounted) {
        setState(() {
          _skipSegments = skipData.segments;
        });
      }
    } catch (e) {
      AppLog.d('[PlayerScreen] Error loading skip segments: $e');
    }
  }

  void _onPlaybackTick(Duration pos) {
    if (_skipSegments.isEmpty) return;

    final dur =
        PlaybackDurationGuard.trusted(
          _player.state.duration,
          reference: _runtimeReference,
        ) ??
        Duration.zero;

    MediaSkipSegment? matched;
    for (final seg in _skipSegments) {
      if (seg.contains(pos, dur)) {
        matched = seg;
        break;
      }
    }

    if (matched != null) {
      if (!_dismissedSegmentKeys.contains(matched.uniqueKey)) {
        // F1: auto-skip intro/recap/credits, ON by default. Credits ride the
        // existing "Skip Intro (Smart)" switch (it already promises the
        // next-episode hand-off); previews NEVER auto-skip. The policy lives
        // in `AutoSkipPolicy` so the rule is unit-tested, not inline.
        final t = matched.type.toLowerCase();
        final autoOn = AutoSkipPolicy.shouldAutoSkipAt(
          t,
          pos,
          autoSkipIntro: PlayerSettings.autoSkipIntro.value,
          autoSkipRecap: PlayerSettings.autoSkipRecap.value,
          autoSkipCredits: PlayerSettings.skipIntroHeuristics.value,
        );
        if (autoOn) {
          _handleSkipSegment(matched);
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'Skipped ${t[0].toUpperCase()}${t.substring(1)} ⏭️',
                ),
                duration: const Duration(seconds: 2),
              ),
            );
          }
          return;
        }
        if (_activeSkipSegment?.uniqueKey != matched.uniqueKey) {
          setState(() {
            _activeSkipSegment = matched;
            _showSkipButton = true;
          });
        }
      }
    } else {
      if (_activeSkipSegment != null) {
        setState(() {
          _activeSkipSegment = null;
          _showSkipButton = false;
        });
      }
    }
  }

  void _handleSkipSegment(MediaSkipSegment seg) {
    _dismissedSegmentKeys.add(seg.uniqueKey);

    // ── Credits/Outro → jump straight to next-episode handoff (Phase 4.1).
    // The countdown overlay (with prefetched source) takes over from here.
    if (seg.type.toLowerCase() == 'credits' &&
        _nextEpisodeEngine.hasNextEpisode) {
      AppLog.d('[SkipSegment] credits skipped → triggering next episode');
      setState(() {
        _showSkipButton = false;
        _activeSkipSegment = null;
      });
      _onPlaybackCompleted();
      return;
    }

    final target = seg.endMs != null
        ? Duration(milliseconds: seg.endMs!)
        : _player.state.duration;

    _onUserSeek(target + const Duration(milliseconds: 300));
    _player.seek(target + const Duration(milliseconds: 300));

    setState(() {
      _showSkipButton = false;
      _activeSkipSegment = null;
    });
  }

  void _handleDismissSkipSegment(MediaSkipSegment seg) {
    _dismissedSegmentKeys.add(seg.uniqueKey);
    setState(() {
      _showSkipButton = false;
      _activeSkipSegment = null;
    });
  }

  // ── Resource Governor integration ─────────────────────────────────────

  /// Governor escalated/de-escalated — retune the player immediately.
  void _onResourceLevelChanged() {
    final lvl = ResourceGovernor.instance.level.value;
    if (lvl == _resourceLevel) return;
    _resourceLevel = lvl;
    _applyResourceLevel(lvl);
  }

  /// Applies mpv knobs for the given resource level (live, no restart).
  Future<void> _applyResourceLevel(ResourceLevel lvl) async {
    try {
      final dynamic platform = _player.platform;
      if (platform == null) return;
      switch (lvl) {
        case ResourceLevel.normal:
          // P3/P9: restore PROFILE buffers — never hardcode 150MB here
          // (that re-blows the phone budget on every de-escalation).
          await platform.setProperty(
            'demuxer-max-bytes',
            '${PlayerSettings.demuxerMaxBytesMB * 1024 * 1024}',
          );
          await platform.setProperty(
            'demuxer-max-back-bytes',
            '${PlayerSettings.demuxerMaxBytesMB * 1024 * 1024 ~/ 3}',
          );
          await platform.setProperty(
            'demuxer-readahead-secs',
            '${PlayerSettings.readaheadSecs}',
          );
          await platform.setProperty('vd-lavc-skiploopfilter', '0');
          await platform.setProperty('vd-lavc-skipidct', '0');
          await platform.setProperty('vd-lavc-skipframe', '0');
          await platform.setProperty('hwdec', 'auto-safe');
        case ResourceLevel.caution:
          // Trim caches & buffers ~50%.
          await platform.setProperty('demuxer-max-bytes', '78643200'); // 75MB
          await platform.setProperty(
            'demuxer-max-back-bytes',
            '25165824',
          ); // 24MB
          await platform.setProperty('demuxer-readahead-secs', '8');
          await platform.setProperty('vd-lavc-skiploopfilter', 'all');
        case ResourceLevel.critical:
          // Minimum viable playback: tiny buffers, skip all loop filters,
          // software-ish decode budget, no Anime4K shader VRAM.
          await platform.setProperty('demuxer-max-bytes', '31457280'); // 30MB
          await platform.setProperty(
            'demuxer-max-back-bytes',
            '10485760',
          ); // 10MB
          await platform.setProperty('demuxer-readahead-secs', '4');
          await platform.setProperty('vd-lavc-skiploopfilter', 'all');
          await platform.setProperty('vd-lavc-skipidct', 'all');
          await platform.setProperty('vd-lavc-skipframe', 'nonref');
          await platform.setProperty('glsl-shaders', ''); // kill Anime4K VRAM
          // Also drop image cache pressure immediately.
          PaintingBinding.instance.imageCache.clear();
      }
    } catch (e) {
      AppLog.d('[PlayerScreen] resource level apply warning: $e');
    }
  }

  // ── Bandwidth-aware START gate (2026-11-09) ─────────────────────────────
  //
  // Runs once per player session, before the first open. Measures the real
  // throughput of the source that is about to play and steps it down when the
  // link cannot sustain it. Manual quality always wins (never called then).
  // A torrent is not measured here (its bytes come from the local engine);
  // its swarm speed is checked during warm-up instead.
  Future<void> _applyStartupQualityGate() async {
    if (_startupCapDone) return;
    _startupCapDone = true;
    if (_qualityChoice != QualityChoice.auto) return;

    final runtime = _runtimeReference;
    final url = _currentSource.url ?? '';
    final isTorrentSource =
        (_currentSource.infoHash ?? '').isNotEmpty ||
        url.startsWith('magnet:');

    double? mbps;
    var ladder = const <Rendition>[];
    if (!isTorrentSource && url.startsWith('http')) {
      final headers = PlayerSettings.resolveStreamHeaders(
        url,
        _currentSource.headers,
      );
      if (QualityService.isHlsUrl(url)) {
        // A playlist's own bytes say nothing about the link: walk to a real
        // segment and read its ladder at the same time.
        final sample = await ThroughputProbe.sampleHls(url, headers: headers);
        mbps = sample.mbps;
        ladder = sample.renditions;
        if (ladder.isNotEmpty && _currentSource.renditions.isEmpty) {
          _currentSource = _currentSource.copyWith(renditions: ladder);
        }
      } else {
        mbps = await ThroughputProbe.measureMbps(
          url,
          headers: headers,
          maxBytes: PlayerSettings.dataSaver.value
              ? 512 * 1024
              : ThroughputProbe.defaultMaxBytes,
        );
      }
    }
    if (mbps != null) _startupMbps = mbps;
    AppLog.d(
      '[Quality] start gate: measured ${mbps?.toStringAsFixed(1) ?? "unknown"} '
      'Mbps, source ${_currentSource.quality} (${_currentSource.addonName})',
    );

    if (mbps != null) {
      final candidates = <StreamSource>[_currentSource];
      for (final s in _failoverChain) {
        if (SourceRanker.fingerprint(s) ==
            SourceRanker.fingerprint(_currentSource)) {
          continue;
        }
        if (_failedFingerprints.contains(SourceRanker.fingerprint(s))) continue;
        candidates.add(s);
      }
      final picked = StartupBandwidthPolicy.pickStart(
        current: _currentSource,
        candidates: candidates,
        mbps: mbps,
        runtime: runtime,
      );
      if (!identical(picked, _currentSource)) {
        AppLog.d(
          '[Quality] start cap: ${_currentSource.quality} → '
          '${picked.quality} (${picked.addonName}) for ${mbps.toStringAsFixed(1)} Mbps',
        );
        if (mounted) {
          setState(() => _currentSource = picked);
        } else {
          _currentSource = picked;
        }
      } else if (StartupBandwidthPolicy.cannotSustain(
        source: _currentSource,
        mbps: mbps,
        runtime: runtime,
      )) {
        // No affordable alternative exists at all: keeping the only source is
        // better than a black screen, but say so in the log for triage.
        AppLog.d(
          '[Quality] no affordable alternative for '
          '${_currentSource.quality} at ${mbps.toStringAsFixed(1)} Mbps — '
          'keeping the only source',
        );
      }
    }

    // HLS masters adapt internally, but mpv opens the top variant first and
    // only backs off after its own window. Cap the FIRST rendition to the
    // best rung this link was measured to sustain.
    if (QualityService.isHlsUrl(_currentSource.url)) {
      // The ladder belongs to the URL that was sampled: a provider step-up
      // replaces it, and then only the coarse table is safe to use.
      final chosen = _currentSource.url == url
          ? StartupBandwidthPolicy.pickRendition(ladder, mbps)
          : null;
      if (chosen != null) {
        _startHlsCapBps = StartupBandwidthPolicy.renditionCapBps(chosen);
        AppLog.d(
          '[Quality] start rendition: ${chosen.label} '
          '(${chosen.bitrate ~/ 1000} kbps) for '
          '${mbps!.toStringAsFixed(1)} Mbps of ${ladder.length} rungs',
        );
      } else {
        _startHlsCapBps = StartupBandwidthPolicy.hlsCapBps(mbps);
      }
    }
  }

  /// Torrent-only byte-growth watchdog.
  ///
  /// mpv reports `buffering`, not an error, while TorrServer is starved, so
  /// the HTTP stall rules (which must never switch on a slow-but-flowing
  /// link) are blind to it. TorrServer's own counters are ground truth: no
  /// new cached bytes for [noGrowthLimit] while playing = dead swarm.
  void _startTorrentStallGuard() {
    _torrentStallWatchdog?.cancel();
    _torrentStallWatchdog = null;

    final hash = _currentSource.infoHash;
    if (hash == null || hash.isEmpty) return;

    var lastBytes = -1;
    var lastGrowth = DateTime.now();
    const noGrowthLimit = 14;

    _torrentStallWatchdog = Timer.periodic(const Duration(seconds: 2), (_) async {
      if (!mounted || _failoverInProgress) return;
      final stats = await TorrentStreamService().refreshStats(hash);
      if (stats == null) return;
      final now = DateTime.now();
      if (stats.loadedBytes > lastBytes) {
        lastBytes = stats.loadedBytes;
        lastGrowth = now;
        return;
      }
      if (!_isPlaying) return;
      final noGrowth = now.difference(lastGrowth).inSeconds;
      if (noGrowth < noGrowthLimit) return;
      // Buffered headroom means the picture is still fed — leave it alone.
      final headroom =
          (_buffered?.inMilliseconds ?? 0) -
          _player.state.position.inMilliseconds;
      if (headroom > 8000) {
        lastGrowth = now; // still plenty to watch; re-arm the window
        return;
      }
      AppLog.d(
        '[Failover] torrent starved: no new bytes for ${noGrowth}s '
        '(${stats.peersLabel} peers, ${stats.speedLabel})',
      );
      // The await above can outlive a switch that just started: a starved
      // OLD swarm must not queue a hop for the source replacing it.
      if (_failoverInProgress) return;
      _attemptSilentFailover(reason: 'torrent-starved');
    });
  }

  // ── Silent Failover (Phase 3.2) ────────────────────────────────────────

  /// Fails a source that never delivers a first frame.
  ///
  /// Position — not `playing` and not buffering flags — is the signal: mpv
  /// keeps reporting `playing: true` and `buffering: true` for a link that is
  /// simply getting no bytes, which is exactly the state both other guards
  /// ignore. Any real progress (>1s of media) disarms this for the session's
  /// current source.
  void _armStartupWatchdog(Duration limit) {
    _startupWatchdog?.cancel();
    _startupBegan = DateTime.now();
    _playbackStartedMeta = null;
    // The previous source's progress must not satisfy this guard.
    _lastProgressPosition = Duration.zero;
    _lastProgressAt = _startupBegan;
    _startupProgress = Duration.zero;
    _lastBufferedSeen = Duration.zero;
    _lastBufferGrowthAt = _startupBegan;
    _startupWatchdog = Timer.periodic(const Duration(seconds: 2), (timer) {
      if (!mounted) {
        timer.cancel();
        _startupWatchdog = null;
        return;
      }
      // Seek-proof: a resume seek moves `position` without playback, so
      // require real forward progress (or a buffered runway) instead.
      final played =
          _startupProgress >= const Duration(seconds: 1) ||
          _lastBufferedSeen >= const Duration(seconds: 4);
      if (played) {
        _recordPlaybackStarted();
        timer.cancel();
        _startupWatchdog = null;
        return;
      }
      if (_failoverInProgress) return;
      final waited = DateTime.now().difference(_startupBegan);
      if (waited < limit) return;
      timer.cancel();
      _startupWatchdog = null;
      AppLog.d(
        '[Failover] startup timeout: no playable frame in ${waited.inSeconds}s '
        '(${_currentSource.quality}, ${_currentSource.addonName})',
      );
      _attemptSilentFailover(reason: 'startup-timeout');
    });
  }

  /// P7: capture the first-frame facts once per source. Attached to the
  /// existing 30 s play event so a title still produces exactly one weighted
  /// play row; a source that dies first produces only its failure row.
  void _recordPlaybackStarted() {
    if (_playbackStartedMeta != null) return;
    final elapsed = DateTime.now().difference(_startupBegan).inMilliseconds;
    _playbackStartedMeta = PlaybackTelemetry.successMeta(
      source: _currentSource.name ?? _currentSource.addonName,
      addon: _currentSource.addonName,
      firstFrameMs: elapsed,
      episode: _currentEpisode?.episode,
    );
  }

  /// P7: one row per failed source, reason from the closed enum.
  void _recordSourceFailure(String failoverReason) {
    final detail = widget.detail;
    if (detail == null) return;
    TasteEventService.record(
      TasteEventKind.play,
      entityType: detail.type.toLowerCase() == 'series' ? 'tv' : 'movie',
      entityId: detail.id,
      title: detail.name,
      genres: detail.genres,
      adult: _isAdultPlayback,
      meta: PlaybackTelemetry.failureMeta(
        source: _currentSource.name ?? _currentSource.addonName,
        addon: _currentSource.addonName,
        reason: PlaybackTelemetry.reasonFromFailover(failoverReason),
      ),
    );
  }

  /// P7: the chain is exhausted. Records the terminal row and reports the
  /// `playback_failed` code through the existing error path.
  void _recordTerminalFailure() {
    final detail = widget.detail;
    final meta = PlaybackTelemetry.terminalMeta(
      reason: PlaybackFailReason.noSource,
      attempts: _playGate.switches,
      sourceCount: _failoverChain.length + 1,
    );
    if (detail != null) {
      TasteEventService.record(
        TasteEventKind.play,
        entityType: detail.type.toLowerCase() == 'series' ? 'tv' : 'movie',
        entityId: detail.id,
        title: detail.name,
        genres: detail.genres,
        adult: _isAdultPlayback,
        meta: meta,
      );
    }
    unawaited(PlaybackTelemetry.reportTerminalFailure(
      PlaybackFailReason.noSource,
    ));
  }

  /// Arms the stall watchdog + last-good recorder once playback starts.
  /// Called from _initStream success and after every successful source switch.
  void _armPlaybackGuards() {
    _guardOpeningTail();
    _lastProgressPosition = Duration.zero;
    _maybeFetchRenditions(); // P9: HLS master → attach ladder in background
    _lastProgressAt = DateTime.now();
    _lastBufferedSeen = _player.state.buffer;
    _lastBufferGrowthAt = _lastProgressAt;
    _startTorrentStallGuard();

    _stallWatchdog?.cancel();
    // P5: stall check every 5s — was 2s. Detection threshold is still a
    // 10s+ no-progress window, so nothing is missed; CPU wakes 60% less.
    _stallWatchdog = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!mounted || _failoverInProgress) return;
      // v1.1.9: chain still ranking → wait (max ~3s), don't fire blind.
      if (_failoverReady != null && _failoverChain.isEmpty) {
        unawaited(
          _failoverReady!.timeout(const Duration(seconds: 3), onTimeout: () {}),
        );
        return;
      }
      final stalled = DateTime.now().difference(_lastProgressAt);
      // Only failover when we believe we SHOULD be playing but position
      // hasn't advanced for 10s+ (not paused, media loaded) AND mpv is not
      // actively buffering. Slow internet just buffers longer — a spinner
      // with data still flowing must never trigger a source switch; only a
      // truly dead stream (no position progress AND no buffering activity)
      // justifies losing the buffered progress to switch sources.
      //
      // A bogus/unknown duration must NOT be able to defeat this rule (the
      // old `duration > 0` condition did exactly that for both dead links
      // and garbage containers): "playing" is the only requirement, the
      // progress timestamp is the real health signal.
      final shouldPlay = _isPlaying || _isBuffering;
      // A dead direct link can report "opened successfully" and then never
      // deliver a duration: the UI sat at 0:00 / 0:00 with controls and no
      // error forever (Cops, dl.vadapav.mov .avi). The same 10s rule now
      // covers it, because it no longer requires a trusted duration.
      final seekGrace = DateTime.now().difference(_lastSeekAt).inSeconds < 8;
      // Buffering alone is not a stall — a slow link legitimately sits in it.
      // What matters is whether the demuxer is still gaining data: a spinner
      // with a frozen buffer will never produce a frame, no matter how long
      // it is left alone.
      final bufferFrozen =
          DateTime.now().difference(_lastBufferGrowthAt).inSeconds >= 15;
      final limit = _isBuffering ? 15 : 10;
      if (shouldPlay &&
          !seekGrace &&
          !(_isBuffering && !bufferFrozen) &&
          stalled.inSeconds >= limit) {
        AppLog.d(
          '[Failover] stall detected: ${stalled.inSeconds}s no progress, '
          'buffering=$_isBuffering bufferFrozen=$bufferFrozen',
        );
        _attemptSilentFailover(reason: 'stall');
      }
    });

    _lastGoodTimer?.cancel();
    if (!_lastGoodRecorded) {
      _lastGoodTimer = Timer(const Duration(seconds: 30), () {
        if (!mounted) return;
        // 30s of healthy playback on this source → record last-good.
        if (_isPlaying &&
            _player.state.position > const Duration(seconds: 25)) {
          _recordLastGoodSource();
          _lastGoodRecorded = true;
        }
      });
    }
  }

  /// A source can open "successfully" yet report its position on the closing
  /// tail — the player then shows a black last frame. Six seconds is enough
  /// for mpv to report a real duration; anything sitting in the tail without
  /// having played is restarted from zero.
  void _guardOpeningTail() {
    _openTailGuard?.cancel();
    _openTailGuard = Timer(const Duration(seconds: 6), () {
      if (!mounted) return;
      final state = _player.state;
      final dur = PlaybackDurationGuard.trusted(
        state.duration,
        reference: _runtimeReference,
      );
      if (dur == null) return;
      if (!PlaybackStartPolicy.isAtTail(state.position, dur)) {
        return;
      }
      AppLog.d(
        '[PlayerScreen] opened on the closing tail '
        '(${state.position.inSeconds}s / ${state.duration.inSeconds}s) '
        '— restarting at 0:00',
      );
      _onUserSeek(Duration.zero);
      _player.seek(Duration.zero);
    });
  }

  void _recordLastGoodSource() {
    final detail = widget.detail;
    if (detail == null) return;
    final titleKey = 'dizzy:${detail.id}';
    final ep = _currentEpisode;
    final episodeKey = (ep != null)
        ? '$titleKey:S${ep.season}E${ep.episode}'
        : null;
    unawaited(
      LastGoodSourceStore.record(
        titleKey: titleKey,
        episodeKey: episodeKey,
        source: _currentSource,
      ),
    );
  }

  /// Failover chain ordered by what the measured link can sustain.
  ///
  /// The ranker prefers the highest resolution, which is right for a fast
  /// link and wrong for a slow one: after a 4K source is rejected for speed,
  /// the next source must not be another 4K file. Sources at/below the
  /// affordable rung come first (original order preserved inside each group).
  List<StreamSource> _affordableChain() {
    final mbps = _startupMbps;
    if (mbps == null || mbps <= 0) return _failoverChain;
    final affordable = StartupBandwidthPolicy.affordableFor(mbps);
    if (affordable == null) return _failoverChain;
    final fits = <StreamSource>[];
    final rest = <StreamSource>[];
    for (final s in _failoverChain) {
      final rung = StartupBandwidthPolicy.rungOf(s);
      if (rung != null && rung.index <= affordable.index) {
        fits.add(s);
      } else {
        rest.add(s);
      }
    }
    if (fits.isEmpty) return _failoverChain;
    return [...fits, ...rest];
  }

  /// Silently switches to the next best-ranked backup source.
  /// Saves position first, then reopens at the same position.
  void _attemptSilentFailover({String reason = 'error'}) {
    if (!mounted) return;
    if (_failoverInProgress) {
      // _initStream itself called us for a torrent rejection while its own
      // failover switch is mid-flight. Queue the next hop instead of
      // dropping it — otherwise the player hangs on the spinner forever.
      _pendingFailoverRequest = true;
      return;
    }

    // P7: the source we are leaving failed; record why before advancing.
    _recordSourceFailure(reason);

    // F1: the gate decides whether we may switch and which source is next.
    // A dead chain (or the switch cap) hands the choice to the picker.
    final next = _playGate.advance(
      chain: _affordableChain(),
      failed: _currentSource,
    );
    if (next == null) {
      _recordTerminalFailure();
      _failoverChain = [];
      _openSourcesPanelWithError(null); // let the user decide now
      return;
    }

    _failoverInProgress = true;
    _torrentStallWatchdog?.cancel();
    _torrentStallWatchdog = null;
    // A half-open source (codec/format failure) often reports a bogus tail
    // position. Carrying that to the backup made the next source open on its
    // last frame (black screen). Resume only after real progress happened.
    final current = _player.state;
    final savedPos = PlaybackStartPolicy.resumeAfterFailover(
      position: current.position,
      confirmedPlayback: _lastProgressPosition > const Duration(seconds: 2),
      duration: PlaybackDurationGuard.trusted(
        current.duration,
        reference: _runtimeReference,
      ),
    );

    AppLog.d(
      '[Failover] $reason → switching to ${next.name ?? next.addonName} '
      '(switch ${_playGate.switches})',
    );

    unawaited(() async {
      try {
        await _player.stop();
        setState(() => _isLoading = true);
        _currentSource = next;
        _bandwidthMeter.reset(); // fresh source → fresh speed history
        _autoEffective = null;
        // Reopen via the standard init path, resuming AT the saved position
        // via Media(start:) — atomic open (no seek-after-open race).
        _resumeAtOverride = savedPos;
        await _initStream();
        _resumeAtOverride = null;
        await _ensureResumePosition(savedPos ?? Duration.zero);
        if (mounted) {
          // F1: one Easy-English line, no source names / no tech words.
          // The real reason went to the admin log above.
          _showAudioHudToast(kTryingNextSourceMessage);
          // Cinema-hall parity: backup source live → guest ko turant sahi
          // position (500ms heartbeat ka wait nahi). host_state me real
          // position hoti hai; same-ref media_switch me 0 hoti — wo KABHI NAHI.
          if (PartySession.instance.isHost) {
            unawaited(_partySession?.sendAction('host_state'));
          }
        }
      } catch (e) {
        AppLog.d('[Failover] switch failed: $e');
        if (mounted) _openSourcesPanelWithError(null);
      } finally {
        _resumeAtOverride = null;
        _failoverInProgress = false;
        if (mounted) _armPlaybackGuards();
        if (mounted && _pendingFailoverRequest) {
          _pendingFailoverRequest = false;
          // Bounded by the gate's switch cap inside _attemptSilentFailover.
          _attemptSilentFailover(reason: 'torrent-unavailable');
        }
      }
    }());
  }

  /// Media(start:) already carries [savedPos], but mpv reports position 0 for
  /// the first frames after open. Reading state immediately false-negatives
  /// and fires a redundant seek, so wait for the first real position/duration
  /// signal (3s cap) and seek at most once — only if the open missed it.
  Future<void> _ensureResumePosition(Duration savedPos) async {
    if (savedPos <= Duration.zero) return;

    final signal = Completer<void>();
    void check(Object? _) {
      if (signal.isCompleted) return;
      if (_player.state.position > Duration.zero ||
          _player.state.duration > Duration.zero) {
        signal.complete();
      }
    }

    final posSub = _player.stream.position.listen(check);
    final durSub = _player.stream.duration.listen(check);
    try {
      await signal.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    } finally {
      await posSub.cancel();
      await durSub.cancel();
    }

    if (!mounted) return;
    if (_player.state.position <= Duration.zero &&
        _player.state.duration > Duration.zero) {
      // Let an in-flight Media(start:) land before intervening.
      await Future.delayed(const Duration(milliseconds: 300));
      if (!mounted) return;
    }
    final state = _player.state;
    final trusted = PlaybackDurationGuard.trusted(
      state.duration,
      reference: _runtimeReference,
    );
    if (trusted != null &&
        state.position < savedPos &&
        savedPos <= trusted + const Duration(seconds: 5)) {
      await _player.seek(savedPos);
    }
  }

  // ── P7: Manual quality (+ P8 auto) ─────────────────────────────────
  //
  // HLS → live `hls-bitrate-max` cap (no reopen). Progressive → reopen the
  // ranked file whose badge matches (same resume pattern as failover;
  // mpv lands the resume on a keyframe). Fail-soft everywhere.
  // [auto]=true → toast gains the "(auto)" suffix, choice is NOT persisted
  // (Auto mode stays Auto; only the effective rendition moves).
  void _applyQualityChoice(QualityChoice choice, {bool auto = false}) {
    setState(() {
      if (!auto) _qualityChoice = choice;
      _activeMenu = null;
    });
    final toast = QualityService.toastFor(choice) + (auto ? ' (auto)' : '');
    if (auto) {
      _autoEffective = choice;
    } else {
      unawaited(_qualityService.save(choice));
      _autoEffective = null;
      _bandwidthMeter.reset();
    }

    final url = _currentSource.url ?? '';
    if (QualityService.isHlsUrl(url)) {
      // P9: exact ladder rung known → cap at ITS bitrate (seamless, no reopen).
      final rung = _currentSource.renditions
          .where((r) => QualityChoice.fromBadge(r.label) == choice)
          .firstOrNull;
      final cap = rung != null && rung.bitrate > 0
          ? rung.bitrate.toString()
          : (choice.maxBitrate?.toString() ?? '0');
      try {
        final np = _player.platform as dynamic;
        np.setProperty('hls-bitrate-max', cap);
      } catch (_) {}
      _showAudioHudToast(toast);
      return;
    }
    if (choice == QualityChoice.auto) {
      _showAudioHudToast(toast);
      return;
    }
    // F1: weak/straining device + AV1 file → prefer the H264 twin (same
    // badge). `SmartQualityPolicy` folds device tier, low-RAM, Low-End Mode
    // and the live resource level into one signal, so a budget phone dodges
    // AV1 even while the governor is still calm. AV1 remains a fallback.
    final capability = SmartQualityPolicy.liveCapability();
    final ranked = [_currentSource, ..._failoverChain]
        .where(
          (s) => !_failedFingerprints.contains(SourceRanker.fingerprint(s)),
        )
        .toList();
    final match = SmartQualityPolicy.pickProgressive(
      ranked: ranked,
      choice: choice,
      capability: capability,
    );
    if (match == null) {
      _showAudioHudToast('That quality is not available for this video.');
      return;
    }
    if (SourceRanker.fingerprint(match) ==
        SourceRanker.fingerprint(_currentSource)) {
      _showAudioHudToast(toast);
      return;
    }
    // The switch is transactional: the player is stopped before the
    // replacement is opened, so a replacement that never starts must put the
    // old source back instead of leaving the user with a dead player
    // ("Keep watching" used to be a lie - nothing was playing any more).
    final previous = _currentSource;
    final savedPos = _player.state.position;
    unawaited(() async {
      try {
        await _player.stop();
        if (!mounted) return;
        setState(() => _isLoading = true);
        _currentSource = match;
        _bandwidthMeter.reset();
        _resumeAtOverride = savedPos > Duration.zero ? savedPos : null;
        final opened = await _initStream();
        _resumeAtOverride = null;
        if (!opened) {
          await _restoreSource(previous, savedPos);
          return;
        }
        if (mounted) _showAudioHudToast(toast);
      } catch (e) {
        AppLog.d('[Quality] switch failed: $e');
        await _restoreSource(previous, savedPos);
      } finally {
        _resumeAtOverride = null;
        if (mounted) _armPlaybackGuards();
      }
    }());
  }

  /// Puts [source] back and reopens it at [position].
  ///
  /// Used when a quality switch could not start its replacement: the player
  /// was already stopped at that point, so the previous source is the only
  /// thing that can restore playback. If it cannot be reopened either, the
  /// sources picker is the last resort.
  Future<void> _restoreSource(StreamSource source, Duration position) async {
    if (!mounted) return;
    AppLog.d(
      '[Quality] restoring ${source.name ?? source.addonName} after a failed '
      'quality switch',
    );
    setState(() {
      _currentSource = source;
      _isLoading = true;
    });
    _resumeAtOverride = position > Duration.zero ? position : null;
    try {
      final opened = await _initStream();
      _resumeAtOverride = null;
      if (!opened) {
        if (mounted) _openSourcesPanelWithError(null);
        return;
      }
      if (mounted) _showAudioHudToast('Kept the previous quality.');
    } catch (e) {
      AppLog.d('[Quality] restore failed: $e');
      if (mounted) _openSourcesPanelWithError(null);
    }
  }

  // ── P9: rendition ladder lazy-fill ────────────────────────────────
  //
  // Any extractor emitting an HLS master automatically grows renditions:
  // fetch → parse → attach. Fail-soft (timeout/offline/bad playlist =
  // no renditions, playback untouched). One flight per source.
  void _maybeFetchRenditions() {
    final url = _currentSource.url ?? '';
    if (!QualityService.isHlsUrl(url)) return;
    if (_currentSource.renditions.isNotEmpty || _renditionsFetching) return;
    _renditionsFetching = true;
    final fp = SourceRanker.fingerprint(_currentSource);
    unawaited(() async {
      try {
        final res = await http
            .get(Uri.parse(url), headers: _currentSource.headers ?? const {})
            .timeout(const Duration(seconds: 8));
        if (res.statusCode != 200 || !mounted) return;
        final parsed = HlsRenditionParser.parseMaster(res.body, url);
        if (parsed.isEmpty) return;
        if (SourceRanker.fingerprint(_currentSource) != fp) return;
        setState(
          () => _currentSource = _currentSource.copyWith(renditions: parsed),
        );
        AppLog.d(
          '[Renditions] attached ${parsed.length} to ${_currentSource.addonName}',
        );
      } catch (_) {
        // P15: silent-but-logged (background network) — playback untouched.
        unawaited(AppErrorLog.log(code: 'renditions_fetch', screen: 'player'));
      } finally {
        _renditionsFetching = false;
      }
    }());
  }

  // ── P8: auto-quality probe ──────────────────────────────────────────
  //
  // HTTP: feeds the meter from demuxer cache-fill (no pings).
  // Applies the stable target ONLY in Auto mode, steady playback.
  // Manual choice always wins — the probe goes quiet.
  void _autoQualityTick() {
    if (!mounted) return;
    if (_qualityChoice != QualityChoice.auto) return;
    if (_isLoading || !_isPlaying) return;
    // A torrent is a single file, so it has no quality ladder to walk
    // (AutoQualityPolicy). Its speed is used before the player opens
    // anything - see StartupBandwidthPolicy and the torrent failure path.
    if (!AutoQualityPolicy.supportsQualitySwitch(_currentSource)) return;
    final url = _currentSource.url ?? '';
    final buf = _buffered;
    if (buf == null) return;
    final aheadSec =
        (buf.inMilliseconds - _player.state.position.inMilliseconds) / 1000.0;
    if (aheadSec < 0) return;
    final assumed =
        QualityChoice.fromBadge(_currentSource.quality)?.maxBitrate ??
        BandwidthMeter.fallbackBitrateBps;
    _bandwidthMeter.addSample(
      at: DateTime.now(),
      bufferedAheadSec: aheadSec,
      assumedBitrateBps: assumed,
    );
    // F1: the meter reports the RAW speed verdict; SmartQualityPolicy owns
    // the Data Saver ceiling so the cap has exactly one home.
    var target = SmartQualityPolicy.autoLadderStep(
      bandwidthTarget: _bandwidthMeter.stableTarget(dataSaver: false),
      dataSaver: PlayerSettings.dataSaver.value,
    );
    // Auto must never step UP to 4K on a link that cannot feed it.
    if (target != null) {
      target = StartupBandwidthPolicy.capAutoTarget(
        target,
        _bandwidthMeter.estimatedMbps,
      );
    }
    if (target == null || target == _autoEffective) return;
    // Already watching at the target rendition → remember, don't toast.
    if (target == QualityChoice.fromBadge(_currentSource.quality) &&
        !QualityService.isHlsUrl(url)) {
      _autoEffective = target;
      return;
    }
    _applyQualityChoice(target, auto: true);
  }

  // ── Next-Episode Autoplay (Phase 2) ────────────────────────────────────

  /// Kicks off a background scrape+probe of the NEXT episode while the
  /// current one plays, so completion can start it in < 1s.
  void _startNextEpisodePrefetch() {
    if (!PlayerSettings.nextEpisodeAutoPlay.value) return;
    final detail = widget.detail;
    if (detail == null || detail.videos.isEmpty) return;
    final s = _currentEpisode?.season;
    final e = _currentEpisode?.episode;
    if (s == null || e == null) return; // movies have no episode context

    _nextEpisodeEngine.startPrefetch(
      type: detail.type,
      id: detail.id,
      title: detail.name,
      allEpisodes: detail.videos,
      currentSeason: s,
      currentEpisode: e,
      year: int.tryParse(detail.year ?? ''),
    );
  }

  /// Playback finished: show the 5s skippable next-episode countdown when
  /// a prefetched source is ready (Netflix-style binge handoff).
  void _onPlaybackCompleted() {
    if (!PlayerSettings.nextEpisodeAutoPlay.value) return;
    if (_nextEpisodeEngine.prefetchedSource == null) return;
    if (_currentEpisode == null) return; // movies don't chain

    // Avoid double-showing if already visible.
    if (_showNextEpisodeCountdown) return;

    setState(() => _showNextEpisodeCountdown = true);
    _announcePrefetchHint(); // P10: guests pre-resolve during the countdown
  }

  /// Starts playing the prefetched next episode (countdown finished or
  /// user tapped "Play now").
  void _playNextEpisode() {
    final src = _nextEpisodeEngine.prefetchedSource;
    final nextEp = _nextEpisodeEngine.prefetchedEpisode;
    if (src == null || nextEp == null) return;

    setState(() => _showNextEpisodeCountdown = false);

    _switchToEpisodeVideo(nextEp, src, prefetched: true);
  }

  /// Cancels the countdown and stays on the (ended) current episode.
  void _cancelNextEpisode() {
    setState(() => _showNextEpisodeCountdown = false);
  }

  /// Switches the player to [nextEp] using verified [source] without
  /// leaving the player route (reuses the in-player episode switch path).
  /// [prefetched]=true (countdown path) → guests get the `ready:true` mark.
  void _switchToEpisodeVideo(
    Video nextEp,
    StreamSource source, {
    bool prefetched = false,
  }) {
    if (!mounted) return;

    setState(() {
      _currentSource = source;
      _currentEpisode = nextEp;
      final showName = widget.detail?.name ?? widget.title;
      final epNum = nextEp.episode ?? 1;
      final sNum = nextEp.season ?? 1;
      _currentTitle = '$showName - S$sNum:E$epNum ${nextEp.title}';
      _isLoading = true;
      _statusMessage = 'Buffering S$sNum:E$epNum...';
      _showEpisodesPanel = false;
      _showSourcesPanel = false;
      _activeMenu = null;
    });

    // Cleanup previous torrent engine if was P2P
    TorrentStreamService().cleanup();

    _rebuildFailoverChain(nextEp);
    _initStream();

    // v1.2.0-P2: host episode change (incl. auto next-ep) re-announces.
    _announceHostMedia(prefetchReady: prefetched);

    // Binge chain continues: re-arm the gated prefetch for THIS
    // episode's successor (fires at 25%/3min into the new episode).
    _prefetchStarted = false;
    _tastePlayLogged = false;
  }

  /// 18+ identity of the stream currently playing — taste, recents, Discord
  /// and log guards all read this one value.
  bool get _isAdultPlayback => AdultMedia.isAdult(
    addonName: _currentSource.addonName,
    mediaId: widget.detail?.id,
    type: widget.detail?.type,
    urls: [_currentSource.url, ...?_currentSource.sources],
  );

  void _savePlaybackProgress() {
    if (widget.detail == null) return;

    final pos = _player.state.position.inSeconds;
    // A bogus duration must never be written into Continue Watching: it would
    // make the resume bar (and the "x min left" label) nonsense forever.
    final dur = _trustedDuration?.inSeconds ?? 0;
    if (dur <= 0) return;

    // Taste log: 30s in means it was really watched, not a mis-tap.
    final detail = widget.detail!;
    if (!_tastePlayLogged && pos >= 30) {
      _tastePlayLogged = true;
      final meta =
          _playbackStartedMeta ??
          PlaybackTelemetry.successMeta(
            source: _currentSource.name ?? _currentSource.addonName,
            addon: _currentSource.addonName,
            firstFrameMs: DateTime.now()
                .difference(_startupBegan)
                .inMilliseconds,
            episode: _currentEpisode?.episode,
          );
      TasteEventService.record(
        TasteEventKind.play,
        entityType: detail.type.toLowerCase() == 'series' ? 'tv' : 'movie',
        entityId: detail.id,
        title: detail.name,
        genres: detail.genres,
        adult: _isAdultPlayback,
        meta: meta,
      );
    }

    ContinueWatchingService.saveProgress(
      detail: widget.detail!,
      episode: _currentEpisode,
      source: _currentSource,
      positionSeconds: pos,
      totalDurationSeconds: dur,
    );
  }

  void _updateDiscordRpc({bool? isPaused}) {
    // Never broadcast an 18+ title, episode or poster to Discord. Idle keeps
    // the presence "present" without naming what is playing.
    if (_isAdultPlayback) {
      DiscordRpcService.instance.clearToIdle();
      return;
    }

    final paused = isPaused ?? !_isPlaying;
    final detail = widget.detail;
    final episode = _currentEpisode;
    final title = detail?.name ?? _currentTitle;
    final poster = widget.backdropUrl ?? detail?.poster ?? detail?.background;

    final type = (detail?.type ?? '').toLowerCase();
    final isAnime =
        type == 'anime' ||
        (detail == null &&
            _currentTitle.toLowerCase().contains('episode') &&
            episode != null);
    final isSeries =
        type == 'series' || type == 'tv' || (!isAnime && episode != null);

    if (isAnime) {
      DiscordRpcService.instance.setWatchingAnime(
        title: title,
        season: episode?.season,
        episode: episode?.episode,
        episodeTitle: episode?.title,
        posterUrl: poster,
        position: _position,
        duration: _duration,
        isPaused: paused,
      );
    } else if (isSeries) {
      DiscordRpcService.instance.setWatchingSeries(
        title: title,
        season: episode?.season,
        episode: episode?.episode,
        episodeTitle: episode?.title,
        posterUrl: poster,
        position: _position,
        duration: _duration,
        isPaused: paused,
      );
    } else {
      DiscordRpcService.instance.setWatchingMovie(
        title: title,
        year: detail?.year,
        posterUrl: poster,
        position: _position,
        duration: _duration,
        isPaused: paused,
      );
    }
  }

  void _onPlayerSettingsChanged() {
    PlayerSettings.applyToPlayer(_player);
  }

  void _handleScreenTap() {
    if (_isLocked) return; // lock mode: single taps ignored
    final now = DateTime.now();
    if (_lastScreenTapTime != null &&
        now.difference(_lastScreenTapTime!) <
            const Duration(milliseconds: 280)) {
      _lastScreenTapTime = null;
      WindowService.instance.toggleFullscreen();
    } else {
      _lastScreenTapTime = now;
      _toggleControls();
    }
  }

  void _toggleLock() {
    setState(() {
      _isLocked = !_isLocked;
      if (_isLocked) {
        // Locking hides controls immediately for clean fullscreen.
        _showControls = false;
        _hideTimer?.cancel();
      } else {
        _startHideControlsTimer();
      }
    });
  }

  /// Sets playback rate and keeps `_playbackRate` in sync (used by the
  /// speed menu, keyboard, and the gesture layer's long-press 2x hold).
  void _setPlaybackRate(double rate) {
    // v1.2.0-T2.8: guest speed locked — host speed wins for everyone.
    if (_partyGuestLocked) {
      _partyToast('Host controls play. You control sound + chat.');
      return;
    }
    setState(() => _playbackRate = rate);
    _player.setRate(rate);
  }
}
