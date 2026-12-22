import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const String kSupabaseUrl = String.fromEnvironment(
  'SUPABASE_URL',
  defaultValue: 'https://YOUR_PROJECT_REF.supabase.co',
);
const String kSupabaseAnonKey = String.fromEnvironment(
  'SUPABASE_ANON_KEY',
  defaultValue: 'YOUR_SUPABASE_PUBLISHABLE_OR_ANON_KEY',
);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Supabase.initialize(
    url: kSupabaseUrl,
    anonKey: kSupabaseAnonKey,
  );
  runApp(const SpotifyCloneApp());
}

class SpotifyCloneApp extends StatelessWidget {
  const SpotifyCloneApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DesiWave',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF121212),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF1DB954),
          surface: Color(0xFF181818),
        ),
        bottomNavigationBarTheme: const BottomNavigationBarThemeData(
          backgroundColor: Color(0xFF121212),
          selectedItemColor: Colors.white,
          unselectedItemColor: Colors.grey,
        ),
      ),
      home: const MainScreen(),
    );
  }
}

class Song {
  final String id;
  final String title;
  final String artist;
  final String genre;
  final Color color;
  final String audioUrl;
  final String? coverUrl;
  final int durationSeconds;
  final String status;

  const Song({
    required this.id,
    required this.title,
    required this.artist,
    required this.genre,
    required this.color,
    required this.audioUrl,
    this.coverUrl,
    required this.durationSeconds,
    this.status = 'approved',
  });

  factory Song.fromMap(Map<String, dynamic> map, int index) {
    const palette = [
      Color(0xFFE91E63),
      Color(0xFF3F51B5),
      Color(0xFF009688),
      Color(0xFFFF5722),
      Color(0xFF795548),
      Color(0xFF607D8B),
    ];
    return Song(
      id: map['id'].toString(),
      title: (map['title'] ?? 'Untitled').toString(),
      artist: (map['artist_name'] ?? 'Indie Creator').toString(),
      genre: (map['genre'] ?? 'Indie').toString(),
      color: palette[index % palette.length],
      audioUrl: (map['audio_url'] ?? '').toString(),
      coverUrl: map['cover_url']?.toString(),
      durationSeconds: (map['duration_seconds'] as num?)?.toInt() ?? 180,
      status: (map['status'] ?? 'approved').toString(),
    );
  }
}

class MainScreen extends StatefulWidget {
  const MainScreen({super.key});

  @override
  State<MainScreen> createState() => _MainScreenState();
}

class _MainScreenState extends State<MainScreen> {
  final SupabaseClient _db = Supabase.instance.client;
  final AudioPlayer _player = AudioPlayer();

  List<Song> _songs = [];
  Set<String> _likedIds = {};
  String _searchQuery = '';
  bool _loadingCatalog = true;

  int _navIndex = 0;
  int _currentIndex = 0;
  bool _isPlaying = false;
  bool _isLoadingAudio = false;
  bool _isDraggingSlider = false;
  double _dragSeconds = 0;
  bool _countedCurrentPlay = false;

  Duration _position = Duration.zero;
  Duration _duration = const Duration(seconds: 180);

  StateSetter? _modalSetState;
  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<void>? _completeSub;
  StreamSubscription<AuthState>? _authSub;

  User? get _currentUser => _db.auth.currentUser;
  Song? get _currentSong =>
      _songs.isEmpty ? null : _songs[_currentIndex.clamp(0, _songs.length - 1)];

  @override
  void initState() {
    super.initState();
    _initAudioListeners();
    _authSub = _db.auth.onAuthStateChange.listen((_) {
      if (!mounted) return;
      _loadLikes();
      setState(() {});
    });
    _bootstrapData();
  }

  Future<void> _bootstrapData() async {
    await _loadSongs();
    await _loadLikes();
  }

  Future<void> _loadSongs() async {
    setState(() => _loadingCatalog = true);
    try {
      final rows = await _db
          .from('songs')
          .select()
          .eq('status', 'approved')
          .order('created_at', ascending: false);

      final parsed = <Song>[];
      for (var i = 0; i < rows.length; i++) {
        parsed.add(Song.fromMap(Map<String, dynamic>.from(rows[i]), i));
      }

      if (!mounted) return;
      setState(() {
        _songs = parsed;
        _loadingCatalog = false;
        if (_songs.isNotEmpty) {
          _duration = Duration(seconds: _songs[0].durationSeconds);
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingCatalog = false);
    }
  }

  Future<void> _loadLikes() async {
    final user = _currentUser;
    if (user == null) {
      if (mounted) setState(() => _likedIds = {});
      return;
    }
    try {
      final rows = await _db
          .from('liked_songs')
          .select('song_id')
          .eq('user_id', user.id);
      if (!mounted) return;
      setState(() {
        _likedIds = rows.map((r) => r['song_id'].toString()).toSet();
      });
    } catch (_) {}
  }

  void _initAudioListeners() {
    _stateSub = _player.onPlayerStateChanged.listen((state) {
      if (!mounted) return;
      setState(() {
        _isPlaying = state == PlayerState.playing;
        if (state == PlayerState.playing || state == PlayerState.paused) {
          _isLoadingAudio = false;
        }
      });
      _refreshModal();
    });

    _durationSub = _player.onDurationChanged.listen((duration) {
      if (!mounted || duration == Duration.zero) return;
      setState(() => _duration = duration);
      _refreshModal();
    });

    _positionSub = _player.onPositionChanged.listen((position) {
      if (!mounted || _isDraggingSlider) return;
      setState(() => _position = position);
      if (!_countedCurrentPlay && position.inSeconds >= 10 && _currentSong != null) {
        _countedCurrentPlay = true;
        _db
            .rpc('increment_play_count', params: {'p_song_id': _currentSong!.id})
            .catchError((_) {});
      }
      _refreshModal();
    });

    _completeSub = _player.onPlayerComplete.listen((_) {
      if (!mounted) return;
      _playNext();
    });
  }

  void _refreshModal() {
    final setter = _modalSetState;
    if (setter != null && mounted) setter(() {});
  }

  Future<void> _selectSongAt(int index, {bool autoPlay = true}) async {
    if (_songs.isEmpty) return;
    final safeIndex = (index + _songs.length) % _songs.length;
    final song = _songs[safeIndex];

    setState(() {
      _currentIndex = safeIndex;
      _position = Duration.zero;
      _duration = Duration(seconds: song.durationSeconds);
      _isLoadingAudio = autoPlay;
      _countedCurrentPlay = false;
    });
    _refreshModal();

    try {
      await _player.stop();
      await _player.setSource(UrlSource(song.audioUrl));
      if (autoPlay) await _player.resume();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isPlaying = false;
        _isLoadingAudio = false;
      });
      _refreshModal();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Playback error: $e')),
      );
    }
  }

  Future<void> _togglePlay() async {
    if (_currentSong == null || _isLoadingAudio) return;
    if (_isPlaying) {
      await _player.pause();
      return;
    }
    if (_player.state == PlayerState.paused || _player.state == PlayerState.completed) {
      setState(() => _isLoadingAudio = true);
      _refreshModal();
      try {
        await _player.resume();
      } catch (_) {
        await _selectSongAt(_currentIndex, autoPlay: true);
      }
    } else {
      await _selectSongAt(_currentIndex, autoPlay: true);
    }
  }

  Future<void> _seekToSeconds(double seconds) async {
    final target = Duration(seconds: seconds.round());
    await _player.seek(target);
    if (!mounted) return;
    setState(() {
      _position = target;
      _isDraggingSlider = false;
    });
    _refreshModal();
  }

  void _playNext() => _selectSongAt(_currentIndex + 1, autoPlay: true);

  void _playPrevious() {
    if (_position.inSeconds > 3) {
      _seekToSeconds(0);
    } else {
      _selectSongAt(_currentIndex - 1, autoPlay: true);
    }
  }

  Future<void> _toggleLike(Song song) async {
    final user = _currentUser;
    if (user == null) {
      _openAuthSheet();
      return;
    }
    final isLiked = _likedIds.contains(song.id);
    setState(() {
      if (isLiked) {
        _likedIds.remove(song.id);
      } else {
        _likedIds.add(song.id);
      }
    });
    _refreshModal();

    try {
      if (isLiked) {
        await _db
            .from('liked_songs')
            .delete()
            .eq('user_id', user.id)
            .eq('song_id', song.id);
      } else {
        await _db.from('liked_songs').insert({'user_id': user.id, 'song_id': song.id});
      }
    } catch (_) {
      await _loadLikes();
    }
  }

  void _openAuthSheet() {
    final emailCtrl = TextEditingController();
    final passCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    bool isSignUp = false;
    bool busy = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF181818),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            20,
            20,
            MediaQuery.of(ctx).viewInsets.bottom + 24,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                isSignUp ? 'Create Creator Account' : 'Sign in to DesiWave',
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              if (isSignUp)
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Creator / Stage Name'),
                ),
              TextField(
                controller: emailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email'),
              ),
              TextField(
                controller: passCtrl,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Password'),
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF1DB954)),
                onPressed: busy
                    ? null
                    : () async {
                        setSheet(() => busy = true);
                        try {
                          if (isSignUp) {
                            await _db.auth.signUp(
                              email: emailCtrl.text.trim(),
                              password: passCtrl.text.trim(),
                              data: {'display_name': nameCtrl.text.trim()},
                            );
                          } else {
                            await _db.auth.signInWithPassword(
                              email: emailCtrl.text.trim(),
                              password: passCtrl.text.trim(),
                            );
                          }
                          if (ctx.mounted) Navigator.pop(ctx);
                        } catch (e) {
                          if (ctx.mounted) {
                            ScaffoldMessenger.of(ctx).showSnackBar(
                              SnackBar(content: Text('$e')),
                            );
                          }
                        } finally {
                          setSheet(() => busy = false);
                        }
                      },
                child: Text(busy ? 'Please wait...' : (isSignUp ? 'Sign Up' : 'Sign In')),
              ),
              TextButton(
                onPressed: () => setSheet(() => isSignUp = !isSignUp),
                child: Text(
                  isSignUp ? 'Already have an account? Sign in' : 'Need an account? Sign up',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openUploadSheet() {
    if (_currentUser == null) {
      _openAuthSheet();
      return;
    }
    final titleCtrl = TextEditingController();
    final artistCtrl = TextEditingController();
    final genreCtrl = TextEditingController(text: 'Indie');
    PlatformFile? audioFile;
    PlatformFile? coverFile;
    bool uploading = false;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF181818),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            20,
            20,
            MediaQuery.of(ctx).viewInsets.bottom + 24,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Submit Track / Podcast',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 4),
              const Text(
                'Uploaded tracks go to pending approval before going live.',
                style: TextStyle(color: Colors.white70, fontSize: 12),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: titleCtrl,
                decoration: const InputDecoration(labelText: 'Track / Episode Title'),
              ),
              TextField(
                controller: artistCtrl,
                decoration: const InputDecoration(labelText: 'Singer / Creator Name'),
              ),
              TextField(
                controller: genreCtrl,
                decoration: const InputDecoration(labelText: 'Genre (Lo-Fi, Podcast, Story)'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: uploading
                    ? null
                    : () async {
                        final res = await FilePicker.platform.pickFiles(type: FileType.audio);
                        if (res != null && res.files.isNotEmpty) {
                          setSheet(() => audioFile = res.files.first);
                        }
                      },
                icon: const Icon(Icons.audiotrack),
                label: Text(audioFile == null ? 'Pick MP3 / Audio File' : audioFile!.name),
              ),
              OutlinedButton.icon(
                onPressed: uploading
                    ? null
                    : () async {
                        final res = await FilePicker.platform.pickFiles(type: FileType.image);
                        if (res != null && res.files.isNotEmpty) {
                          setSheet(() => coverFile = res.files.first);
                        }
                      },
                icon: const Icon(Icons.image),
                label: Text(coverFile == null ? 'Pick Cover Art (Optional)' : coverFile!.name),
              ),
              const SizedBox(height: 14),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: const Color(0xFF1DB954)),
                onPressed: uploading || audioFile?.path == null || titleCtrl.text.trim().isEmpty
                    ? null
                    : () async {
                        setSheet(() => uploading = true);
                        try {
                          final uid = _currentUser!.id;
                          final stamp = DateTime.now().millisecondsSinceEpoch;
                          final audioPath = '$uid/${stamp}_${audioFile!.name}';
                          await _db.storage
                              .from('audio-files')
                              .upload(audioPath, File(audioFile!.path!));
                          final audioUrl =
                              _db.storage.from('audio-files').getPublicUrl(audioPath);

                          String? coverUrl;
                          if (coverFile?.path != null) {
                            final coverPath = '$uid/${stamp}_${coverFile!.name}';
                            await _db.storage
                                .from('cover-art')
                                .upload(coverPath, File(coverFile!.path!));
                            coverUrl =
                                _db.storage.from('cover-art').getPublicUrl(coverPath);
                          }

                          await _db.from('songs').insert({
                            'creator_id': uid,
                            'title': titleCtrl.text.trim(),
                            'artist_name': artistCtrl.text.trim().isEmpty
                                ? 'Creator'
                                : artistCtrl.text.trim(),
                            'genre': genreCtrl.text.trim().isEmpty
                                ? 'Indie'
                                : genreCtrl.text.trim(),
                            'audio_url': audioUrl,
                            'cover_url': coverUrl,
                            'status': 'pending',
                          });

                          if (ctx.mounted) {
                            Navigator.pop(ctx);
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Submitted for approval!')),
                            );
                          }
                        } catch (e) {
                          if (ctx.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Upload failed: $e')),
                            );
                          }
                        } finally {
                          setSheet(() => uploading = false);
                        }
                      },
                child: Text(uploading ? 'Uploading...' : 'Submit for Approval'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _openFullPlayer() {
    final song = _currentSong;
    if (song == null) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) {
          _modalSetState = setModalState;
          final active = _currentSong ?? song;
          final isLiked = _likedIds.contains(active.id);
          final totalSeconds = (_duration.inSeconds > 0
                  ? _duration.inSeconds
                  : active.durationSeconds)
              .toDouble();
          final currentSeconds = (_isDraggingSlider
                  ? _dragSeconds
                  : _position.inSeconds.toDouble())
              .clamp(0.0, totalSeconds);

          return Container(
            height: MediaQuery.of(context).size.height * 0.92,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [active.color.withValues(alpha: 0.85), const Color(0xFF121212)],
              ),
              borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.keyboard_arrow_down, size: 32),
                      onPressed: () => Navigator.pop(context),
                    ),
                    const Text(
                      'PLAYING NOW',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.2,
                      ),
                    ),
                    IconButton(icon: const Icon(Icons.refresh), onPressed: _loadSongs),
                  ],
                ),
                const Spacer(),
                Container(
                  width: double.infinity,
                  height: 290,
                  decoration: BoxDecoration(
                    color: active.color,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(Icons.music_note, size: 110, color: Colors.white70),
                ),
                const Spacer(),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            active.title,
                            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            active.artist,
                            style: const TextStyle(fontSize: 15, color: Colors.white70),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        isLiked ? Icons.favorite : Icons.favorite_border,
                        color: isLiked ? const Color(0xFF1DB954) : Colors.white,
                      ),
                      onPressed: () => _toggleLike(active),
                    ),
                  ],
                ),
                Slider(
                  min: 0,
                  max: totalSeconds > 0 ? totalSeconds : 1,
                  value: currentSeconds,
                  onChangeStart: (v) {
                    _isDraggingSlider = true;
                    _dragSeconds = v;
                    setModalState(() {});
                  },
                  onChanged: (v) {
                    _dragSeconds = v;
                    setModalState(() {});
                  },
                  onChangeEnd: _seekToSeconds,
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _formatTime(currentSeconds.round()),
                      style: const TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                    Text(
                      _formatTime(totalSeconds.round()),
                      style: const TextStyle(fontSize: 12, color: Colors.white70),
                    ),
                  ],
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.skip_previous, size: 38),
                      onPressed: _playPrevious,
                    ),
                    GestureDetector(
                      onTap: _togglePlay,
                      child: CircleAvatar(
                        radius: 34,
                        backgroundColor: Colors.white,
                        child: _isLoadingAudio
                            ? const SizedBox(
                                width: 26,
                                height: 26,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: Colors.black,
                                ),
                              )
                            : Icon(
                                _isPlaying ? Icons.pause : Icons.play_arrow,
                                size: 38,
                                color: Colors.black,
                              ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(Icons.skip_next, size: 38),
                      onPressed: _playNext,
                    ),
                  ],
                ),
                const SizedBox(height: 20),
              ],
            ),
          );
        },
      ),
    ).whenComplete(() => _modalSetState = null);
  }

  String _formatTime(int sec) => '${sec ~/ 60}:${(sec % 60).toString().padLeft(2, '0')}';

  @override
  void dispose() {
    _stateSub?.cancel();
    _durationSub?.cancel();
    _positionSub?.cancel();
    _completeSub?.cancel();
    _authSub?.cancel();
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            IndexedStack(
              index: _navIndex,
              children: [_buildHomeTab(), _buildSearchTab(), _buildLibraryTab()],
            ),
            if (_currentSong != null)
              Positioned(left: 8, right: 8, bottom: 8, child: _buildMiniPlayer(_currentSong!)),
          ],
        ),
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _navIndex,
        onTap: (i) => setState(() => _navIndex = i),
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.home), label: 'Home'),
          BottomNavigationBarItem(icon: Icon(Icons.search), label: 'Search'),
          BottomNavigationBarItem(icon: Icon(Icons.library_music), label: 'Library'),
        ],
      ),
    );
  }

  Widget _buildHomeTab() {
    if (_loadingCatalog) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_songs.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('No approved tracks yet.'),
            const SizedBox(height: 12),
            ElevatedButton(onPressed: _openUploadSheet, child: const Text('Submit First Track')),
          ],
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Indie & Podcasts',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            Row(
              children: [
                IconButton(icon: const Icon(Icons.upload_file), onPressed: _openUploadSheet),
                IconButton(
                  icon: Icon(_currentUser == null ? Icons.login : Icons.person),
                  onPressed: _openAuthSheet,
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),
        ...List.generate(_songs.length, (index) {
          final song = _songs[index];
          final liked = _likedIds.contains(song.id);
          return ListTile(
            contentPadding: const EdgeInsets.symmetric(vertical: 4),
            leading: Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: song.color,
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Icon(Icons.music_note, color: Colors.white),
            ),
            title: Text(song.title, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text(
              '${song.artist} • ${song.genre}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: IconButton(
              icon: Icon(
                liked ? Icons.favorite : Icons.favorite_border,
                color: liked ? const Color(0xFF1DB954) : Colors.grey,
              ),
              onPressed: () => _toggleLike(song),
            ),
            onTap: () => _selectSongAt(index, autoPlay: true),
          );
        }),
      ],
    );
  }

  Widget _buildSearchTab() {
    final q = _searchQuery.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _songs
        : _songs
            .where(
              (s) =>
                  s.title.toLowerCase().contains(q) ||
                  s.artist.toLowerCase().contains(q) ||
                  s.genre.toLowerCase().contains(q),
            )
            .toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
      children: [
        TextField(
          onChanged: (v) => setState(() => _searchQuery = v),
          decoration: InputDecoration(
            hintText: 'Search tracks, singers, podcasts...',
            prefixIcon: const Icon(Icons.search),
            filled: true,
            fillColor: const Color(0xFF282828),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        const SizedBox(height: 16),
        ...filtered.map((song) {
          final realIndex = _songs.indexWhere((s) => s.id == song.id);
          return ListTile(
            leading: Icon(Icons.play_circle_fill, color: song.color, size: 36),
            title: Text(song.title),
            subtitle: Text('${song.artist} • ${song.genre}'),
            onTap: () => _selectSongAt(realIndex < 0 ? 0 : realIndex, autoPlay: true),
          );
        }),
      ],
    );
  }

  Widget _buildLibraryTab() {
    final likedSongs = _songs.where((s) => _likedIds.contains(s.id)).toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'Your Library',
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            ElevatedButton.icon(
              onPressed: _openUploadSheet,
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Upload'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_currentUser != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () async {
                await _db.auth.signOut();
              },
              child: Text('Sign out (${_currentUser!.email ?? 'user'})'),
            ),
          ),
        const SizedBox(height: 8),
        if (likedSongs.isEmpty)
          const Text('No liked songs yet.', style: TextStyle(color: Colors.white70))
        else
          ...likedSongs.map((song) {
            final idx = _songs.indexWhere((s) => s.id == song.id);
            return ListTile(
              leading: const Icon(Icons.favorite, color: Color(0xFF1DB954)),
              title: Text(song.title),
              subtitle: Text(song.artist),
              onTap: () => _selectSongAt(idx < 0 ? 0 : idx, autoPlay: true),
            );
          }),
      ],
    );
  }

  Widget _buildMiniPlayer(Song song) {
    return GestureDetector(
      onTap: _openFullPlayer,
      child: Container(
        height: 60,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: const Color(0xFF282828),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: song.color,
                borderRadius: BorderRadius.circular(4),
              ),
              child: const Icon(Icons.music_note, color: Colors.white, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    song.title,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    song.artist,
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            IconButton(
              icon: _isLoadingAudio
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Icon(_isPlaying ? Icons.pause : Icons.play_arrow, color: Colors.white, size: 28),
              onPressed: _togglePlay,
            ),
          ],
        ),
      ),
    );
  }
}
