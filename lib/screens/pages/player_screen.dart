import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:glopplayer/controllers/favorites_controller.dart';
import 'package:glopplayer/db/player_style_store_db.dart';
import 'package:glopplayer/services/lyrics_service.dart';
import 'package:glopplayer/services/lyrics_song.dart';
import 'package:glopplayer/widgets/speed_Button_player.dart';
import 'package:just_audio/just_audio.dart';
import 'package:on_audio_query/on_audio_query.dart';
import 'package:palette_generator/palette_generator.dart';
import 'package:provider/provider.dart';

import '../../controllers/player_controller.dart';
import '../../utils/format_utils.dart';
import '../../widgets/add_to_playlist_dialog.dart';
import '../../widgets/artwork_thumbnail.dart';

/// Os 4 visuais do player. Cada música cai num deles automaticamente
/// (id % 4) e o usuário pode trocar no botão de paleta.

extension on PlayerStyle {
  String get label => switch (this) {
        PlayerStyle.vinyl => 'VINIL',
        PlayerStyle.glass => 'VIDRO',
        PlayerStyle.neon => 'NEON',
        PlayerStyle.wave => 'ONDA',
      };

  Color get fallbackAccent => switch (this) {
        PlayerStyle.vinyl => const Color(0xFFE53935),
        PlayerStyle.glass => const Color(0xFF8FA8FF),
        PlayerStyle.neon => const Color(0xFF00E5FF),
        PlayerStyle.wave => const Color(0xFFFFB300),
      };

  Color get fallbackBg => switch (this) {
        PlayerStyle.vinyl => const Color(0xFF3A1210),
        PlayerStyle.glass => const Color(0xFF1B2A4A),
        PlayerStyle.neon => const Color(0xFF001E26),
        PlayerStyle.wave => const Color(0xFF3B1F5C),
      };
}

/// Tela "Tocando Agora" com visual diferente por música:
/// - vinil girando com anel de progresso circular
/// - vidro: fundo desfocado da capa + cartão arredondado
/// - neon: anel pontilhado com brilho
/// - onda: capa empilhada + forma de onda clicável
class PlayerScreen extends StatefulWidget {
  final Future<void> Function(SongModel song)? onDeleteSong;
  final Future<String?> Function(SongModel song)? lyricsFetcher;

  const PlayerScreen({
    super.key,
    this.onDeleteSong,
    this.lyricsFetcher,
  });

  @override
  State<PlayerScreen> createState() => _StyledPlayerScreenState();
}

class _StyledPlayerScreenState extends State<PlayerScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin;

  // Loop A-B
  Duration? _pointA;
  Duration? _pointB;
  StreamSubscription<Duration>? _abSub;

  PlayerStyle _styleFor(SongModel song) => _store.resolve(song.id);

  // Capa / paleta da música atual
  int? _loadedSongId;
  Uint8List? _artBytes;
  Color? _bgColor;
  Color? _accentColor;

  // Estilo escolhido manualmente (senão usa id % 4)
  final _store = PlayerStyleStore.instance;

  // Cache da forma de onda
  int? _barsId;
  List<double> _bars = const [];

  @override
  void initState() {
    super.initState();
    _spin =
        AnimationController(vsync: this, duration: const Duration(seconds: 14));
    _store.addListener(_onStyleChanged);
    _store.init(); // idempotente
  }

  void _onStyleChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _store.removeListener(_onStyleChanged);
    _abSub?.cancel();
    _spin.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------- helpers

  Color _boost(Color c) {
    final h = HSLColor.fromColor(c);
    return h
        .withSaturation(h.saturation.clamp(0.55, 1.0).toDouble())
        .withLightness(h.lightness.clamp(0.5, 0.68).toDouble())
        .toColor();
  }

  List<double> _barsFor(int id) {
    if (_barsId == id) return _bars;
    final r = math.Random(id);
    _bars = List.generate(48, (i) {
      final envelope = 0.55 + 0.45 * math.sin(math.pi * i / 47);
      return (0.2 + r.nextDouble() * 0.8) * envelope;
    });
    _barsId = id;
    return _bars;
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _syncSpin(bool playing) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (playing && !_spin.isAnimating) {
        _spin.repeat();
      } else if (!playing && _spin.isAnimating) {
        _spin.stop();
      }
    });
  }

  Future<void> _loadSong(SongModel song) async {
    if (_loadedSongId == song.id) return;
    _loadedSongId = song.id;

    // Troca de música: zera o loop A-B
    _abSub?.cancel();
    _abSub = null;
    _pointA = null;
    _pointB = null;

    Uint8List? bytes;
    try {
      bytes = await ArtworkThumbnail.fetchBytes(song.id, ArtworkType.AUDIO);
    } catch (_) {}
    if (!mounted || _loadedSongId != song.id) return;

    Color? bg;
    Color? accent;
    if (bytes != null) {
      try {
        final palette = await PaletteGenerator.fromImageProvider(
          MemoryImage(bytes),
          size: const Size(100, 100),
          maximumColorCount: 16,
        );
        bg = palette.darkMutedColor?.color ??
            palette.dominantColor?.color ??
            palette.darkVibrantColor?.color;
        accent = palette.vibrantColor?.color ??
            palette.lightVibrantColor?.color ??
            palette.dominantColor?.color;
      } catch (_) {}
    }
    if (!mounted || _loadedSongId != song.id) return;
    setState(() {
      _artBytes = bytes;
      _bgColor = bg;
      _accentColor = accent;
    });
  }

  void _handleAbTap(PlayerController controller) {
    setState(() {
      if (_pointA == null) {
        _pointA = controller.player.position;
      } else if (_pointB == null) {
        _pointB = controller.player.position;
        if (_pointB! <= _pointA!) {
          _pointB = null;
          return;
        }
        _abSub?.cancel();
        _abSub = controller.player.positionStream.listen((pos) {
          if (_pointA != null && _pointB != null && pos >= _pointB!) {
            controller.seek(_pointA!);
          }
        });
      } else {
        _abSub?.cancel();
        _abSub = null;
        _pointA = null;
        _pointB = null;
      }
    });
  }

  String get _abLabel {
    if (_pointA == null) return 'A-B';
    if (_pointB == null) return 'A…';
    return 'A-B ●';
  }

  void _skip(PlayerController c, int seconds) {
    final dur = c.player.duration ?? Duration.zero;
    var t = c.player.position + Duration(seconds: seconds);
    if (t < Duration.zero) t = Duration.zero;
    if (dur > Duration.zero && t > dur) t = dur;
    c.seek(t);
  }

  Future<void> _toggleFavorite(SongModel song) async {
    final favorites = context.read<FavoritesController?>();
    if (favorites == null) return;
    final isNowFavorite = await favorites.toggle(song);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        duration: const Duration(seconds: 1),
        content: Text(
          isNowFavorite ? 'Adicionada aos favoritos' : 'Removida dos favoritos',
        ),
      ),
    );
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<PlayerController>();
    final song = controller.currentSong;

    if (song == null) {
      return const Scaffold(
        body: Center(child: Text('Nenhuma música selecionada')),
      );
    }

    if (_loadedSongId != song.id) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _loadSong(song);
      });
    }

    final style = _styleFor(song);
    final bg = _bgColor ?? style.fallbackBg;
    final raw = _accentColor;
    final accent = (raw != null && HSLColor.fromColor(raw).saturation > 0.2)
        ? _boost(raw)
        : style.fallbackAccent;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(child: _background(style, bg, accent)),
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Column(
                children: [
                  _topBar(song, style, accent),
                  Expanded(
                    child: Center(
                      child: LayoutBuilder(
                        builder: (context, box) {
                          final size = math.min(box.maxWidth, box.maxHeight);
                          return _art(style, song, controller, size, accent);
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  _titleBlock(song, style, controller, accent),
                  const SizedBox(height: 8),
                  _seekBar(style, song, controller, accent),
                  const SizedBox(height: 8),
                  _controls(style, controller, accent),
                  const SizedBox(height: 12),
                  _secondaryRow(song, style, controller),
                  const SizedBox(height: 12),
                  LyricsPreviewBar(
                    song: song,
                    lyricsFetcher:
                        widget.lyricsFetcher ?? LyricsService.instance.fetch,
                    onTap: () => _showLyricsSheet(context, song),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------- background

  Widget _background(PlayerStyle style, Color bg, Color accent) {
    switch (style) {
      case PlayerStyle.vinyl:
        return AnimatedContainer(
          duration: const Duration(milliseconds: 600),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              stops: const [0.0, 0.6, 1.0],
              colors: [
                Color.lerp(bg, Colors.black, 0.15)!,
                Color.lerp(bg, Colors.black, 0.75)!,
                Colors.black,
              ],
            ),
          ),
        );
      case PlayerStyle.glass:
        final bytes = _artBytes;
        return Stack(
          fit: StackFit.expand,
          children: [
            if (bytes != null)
              ClipRect(
                child: Transform.scale(
                  scale: 1.4,
                  child: ImageFiltered(
                    imageFilter: ui.ImageFilter.blur(sigmaX: 45, sigmaY: 45),
                    child: Image.memory(bytes, fit: BoxFit.cover),
                  ),
                ),
              )
            else
              Container(color: bg),
            Container(color: Colors.black.withOpacity(0.5)),
          ],
        );
      case PlayerStyle.neon:
        return AnimatedContainer(
          duration: const Duration(milliseconds: 600),
          decoration: BoxDecoration(
            color: Colors.black,
            gradient: RadialGradient(
              center: const Alignment(0, -0.35),
              radius: 1.0,
              colors: [accent.withOpacity(0.28), Colors.black],
            ),
          ),
        );
      case PlayerStyle.wave:
        return AnimatedContainer(
          duration: const Duration(milliseconds: 600),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color.lerp(accent, Colors.black, 0.35)!,
                Color.lerp(bg, Colors.black, 0.6)!,
                Colors.black,
              ],
            ),
          ),
        );
    }
  }

  // ---------------------------------------------------------------- top bar

  Widget _topBar(SongModel song, PlayerStyle style, Color accent) {
    return Row(
      children: [
        IconButton(
          icon: const Icon(Icons.keyboard_arrow_down, color: Colors.white),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'TOCANDO AGORA',
                style: TextStyle(
                  fontSize: 11,
                  letterSpacing: 0.8,
                  fontWeight: FontWeight.w600,
                  color: Colors.white70,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                style.label,
                style: TextStyle(
                  fontSize: 10,
                  letterSpacing: 2.5,
                  fontWeight: FontWeight.w800,
                  color: accent,
                ),
              ),
            ],
          ),
        ),
        Consumer<FavoritesController?>(
          builder: (context, favorites, _) {
            final isFavorite = favorites?.isFavorite(song.id) ?? false;
            return IconButton(
              icon: Icon(
                isFavorite ? Icons.favorite : Icons.favorite_border,
                color: isFavorite ? Colors.redAccent : Colors.white,
              ),
              tooltip: isFavorite ? 'Remover dos favoritos' : 'Favoritar',
              onPressed: favorites == null ? null : () => _toggleFavorite(song),
            );
          },
        ),
        IconButton(
          icon: const Icon(Icons.more_vert, color: Colors.white),
          tooltip: 'Mais opções',
          onPressed: () => _showOptionsSheet(context, song),
        ),
      ],
    );
  }

  // -------------------------------------------------------------------- art

  Widget _artwork(SongModel song, {double radius = 0, bool circle = false}) {
    final art = SizedBox.expand(
      child: ArtworkThumbnail(
        id: song.id,
        type: ArtworkType.AUDIO,
        borderRadius: radius,
      ),
    );
    if (circle) return ClipOval(child: art);
    return ClipRRect(borderRadius: BorderRadius.circular(radius), child: art);
  }

  Widget _art(PlayerStyle style, SongModel song, PlayerController c,
      double size, Color accent) {
    return switch (style) {
      PlayerStyle.vinyl => _vinylArt(song, c, size, accent),
      PlayerStyle.glass => _glassArt(song, c, size, accent),
      PlayerStyle.neon => _neonArt(song, c, size, accent),
      PlayerStyle.wave => _waveArt(song, c, size, accent),
    };
  }

  /// Anel de progresso que também serve de seek (arrastar na borda).
  Widget _seekRing(PlayerController c, double size, Color accent,
      {required bool dashed, required Widget child}) {
    return SizedBox(
      width: size,
      height: size,
      child: StreamBuilder<Duration>(
        stream: c.player.positionStream,
        builder: (context, snap) {
          final pos = snap.data ?? Duration.zero;
          final dur = c.player.duration ?? Duration.zero;
          final progress = dur.inMilliseconds > 0
              ? (pos.inMilliseconds / dur.inMilliseconds)
                  .clamp(0.0, 1.0)
                  .toDouble()
              : 0.0;

          void seekAt(Offset p) {
            if (dur.inMilliseconds <= 0) return;
            final center = Offset(size / 2, size / 2);
            final v = p - center;
            if (v.distance < size * 0.38) return; // só a borda controla
            var a = math.atan2(v.dy, v.dx) + math.pi / 2;
            if (a < 0) a += 2 * math.pi;
            final f = a / (2 * math.pi);
            c.seek(Duration(milliseconds: (dur.inMilliseconds * f).round()));
          }

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (d) => seekAt(d.localPosition),
            onPanUpdate: (d) => seekAt(d.localPosition),
            child: Stack(
              children: [
                Positioned.fill(
                  child: CustomPaint(
                    painter: _RingPainter(
                      progress: progress,
                      color: accent,
                      dashed: dashed,
                    ),
                  ),
                ),
                Positioned.fill(child: child),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _vinylArt(
      SongModel song, PlayerController c, double size, Color accent) {
    final inner = size * 0.85;
    return StreamBuilder<bool>(
      stream: c.player.playingStream,
      builder: (context, snap) {
        _syncSpin(snap.data ?? false);
        return _seekRing(
          c,
          size,
          accent,
          dashed: false,
          child: Padding(
            padding: EdgeInsets.all(size * 0.075),
            child: RotationTransition(
              turns: _spin,
              child: SizedBox.expand(
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned.fill(
                      child: CustomPaint(painter: _VinylPainter()),
                    ),
                    SizedBox(
                      width: inner * 0.4,
                      height: inner * 0.4,
                      child: _artwork(song, circle: true),
                    ),
                    Container(
                      width: 10,
                      height: 10,
                      decoration: const BoxDecoration(
                        color: Colors.black,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _neonArt(
      SongModel song, PlayerController c, double size, Color accent) {
    return _seekRing(
      c,
      size,
      accent,
      dashed: true,
      child: Padding(
        padding: EdgeInsets.all(size * 0.1),
        child: Container(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: accent.withOpacity(0.45),
                blurRadius: 40,
                spreadRadius: 2,
              ),
            ],
          ),
          child: _artwork(song, circle: true),
        ),
      ),
    );
  }

  Widget _glassArt(
      SongModel song, PlayerController c, double size, Color accent) {
    return StreamBuilder<bool>(
      stream: c.player.playingStream,
      builder: (context, snap) {
        final playing = snap.data ?? false;
        return AnimatedScale(
          scale: playing ? 1.0 : 0.9,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutBack,
          child: Container(
            width: size * 0.92,
            height: size * 0.92,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(32),
              border: Border.all(color: Colors.white24, width: 1.5),
              boxShadow: [
                BoxShadow(
                  color: accent.withOpacity(0.35),
                  blurRadius: 50,
                  offset: const Offset(0, 24),
                ),
              ],
            ),
            child: _artwork(song, radius: 32),
          ),
        );
      },
    );
  }

  Widget _waveArt(
      SongModel song, PlayerController c, double size, Color accent) {
    final s = size * 0.86;
    return StreamBuilder<bool>(
      stream: c.player.playingStream,
      builder: (context, snap) {
        final playing = snap.data ?? false;
        return SizedBox(
          width: s,
          height: s,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: Transform.rotate(
                  angle: -0.07,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: accent.withOpacity(0.35),
                      borderRadius: BorderRadius.circular(28),
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: Transform.rotate(
                  angle: 0.04,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(28),
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: AnimatedScale(
                  scale: playing ? 1.0 : 0.94,
                  duration: const Duration(milliseconds: 300),
                  child: _artwork(song, radius: 24),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  // ------------------------------------------------------------ title/seek

  Widget _titleBlock(
      SongModel song, PlayerStyle style, PlayerController c, Color accent) {
    final centered = style == PlayerStyle.vinyl || style == PlayerStyle.neon;
    final isWave = style == PlayerStyle.wave;
    final isNeon = style == PlayerStyle.neon;
    final align = centered ? TextAlign.center : TextAlign.start;

    return Column(
      crossAxisAlignment:
          centered ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      children: [
        Align(
          alignment: centered ? Alignment.center : Alignment.centerLeft,
          child: Text(
            song.title,
            textAlign: align,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: Colors.white,
              fontSize: isWave ? 26 : 21,
              fontWeight: isWave ? FontWeight.w900 : FontWeight.bold,
              letterSpacing: isNeon ? 1.2 : 0,
              shadows: isNeon ? [Shadow(color: accent, blurRadius: 14)] : null,
            ),
          ),
        ),
        const SizedBox(height: 4),
        Align(
          alignment: centered ? Alignment.center : Alignment.centerLeft,
          child: Text(
            song.artist ?? 'Artista desconhecido',
            textAlign: align,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70, fontSize: 14),
          ),
        ),
        if (centered) ...[
          const SizedBox(height: 6),
          StreamBuilder<Duration>(
            stream: c.player.positionStream,
            builder: (context, snap) {
              final pos = snap.data ?? Duration.zero;
              final dur = c.player.duration ?? Duration.zero;
              return Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: _fmt(pos),
                      style: const TextStyle(color: Colors.white),
                    ),
                    TextSpan(
                      text: ' / ${_fmt(dur)}',
                      style: const TextStyle(color: Colors.white54),
                    ),
                  ],
                ),
                style: const TextStyle(fontSize: 13),
              );
            },
          ),
        ],
      ],
    );
  }

  Widget _seekBar(
      PlayerStyle style, SongModel song, PlayerController c, Color accent) {
    if (style == PlayerStyle.vinyl || style == PlayerStyle.neon) {
      return const SizedBox.shrink(); // esses usam o anel
    }
    return StreamBuilder<Duration>(
      stream: c.player.positionStream,
      builder: (context, snap) {
        final pos = snap.data ?? Duration.zero;
        final dur = c.player.duration ?? Duration.zero;
        final maxMs =
            dur.inMilliseconds > 0 ? dur.inMilliseconds.toDouble() : 1.0;
        final value = pos.inMilliseconds.clamp(0, maxMs.toInt()).toDouble();

        Widget bar;
        if (style == PlayerStyle.glass) {
          bar = SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              activeTrackColor: accent,
              thumbColor: Colors.white,
              inactiveTrackColor: Colors.white24,
              overlayShape: SliderComponentShape.noOverlay,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
            ),
            child: Slider(
              value: value,
              max: maxMs,
              onChanged: (v) => c.seek(Duration(milliseconds: v.toInt())),
            ),
          );
        } else {
          bar = SizedBox(
            height: 56,
            child: LayoutBuilder(
              builder: (context, box) {
                void seekAt(double dx) {
                  if (dur.inMilliseconds <= 0) return;
                  final f = (dx / box.maxWidth).clamp(0.0, 1.0).toDouble();
                  c.seek(
                      Duration(milliseconds: (dur.inMilliseconds * f).round()));
                }

                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: (d) => seekAt(d.localPosition.dx),
                  onHorizontalDragUpdate: (d) => seekAt(d.localPosition.dx),
                  child: CustomPaint(
                    size: Size(box.maxWidth, 56),
                    painter: _WavePainter(
                      bars: _barsFor(song.id),
                      progress: value / maxMs,
                      color: accent,
                    ),
                  ),
                );
              },
            ),
          );
        }

        return Column(
          children: [
            bar,
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_fmt(pos),
                      style:
                          const TextStyle(color: Colors.white60, fontSize: 12)),
                  Text(_fmt(dur),
                      style:
                          const TextStyle(color: Colors.white60, fontSize: 12)),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  // --------------------------------------------------------------- controls

  Widget _playButton(PlayerStyle style, PlayerController c, Color accent) {
    return StreamBuilder<PlayerState>(
      stream: c.player.playerStateStream,
      builder: (context, snap) {
        final playing = snap.data?.playing ?? false;
        final ps = snap.data?.processingState;
        final loading =
            ps == ProcessingState.loading || ps == ProcessingState.buffering;

        final isWave = style == PlayerStyle.wave;
        final isCircle =
            style == PlayerStyle.vinyl || style == PlayerStyle.neon;
        final w = isWave ? 112.0 : 68.0;
        const h = 68.0;

        Color fill;
        Color iconColor;
        BoxBorder? border;
        List<BoxShadow>? shadow;
        double radius = 26;

        switch (style) {
          case PlayerStyle.vinyl:
            fill = accent;
            iconColor = Colors.white;
            shadow = [
              BoxShadow(color: accent.withOpacity(0.4), blurRadius: 24),
            ];
            break;
          case PlayerStyle.glass:
            fill = Colors.white.withOpacity(0.16);
            iconColor = Colors.white;
            border = Border.all(color: Colors.white30, width: 1.2);
            radius = 26;
            break;
          case PlayerStyle.neon:
            fill = Colors.transparent;
            iconColor = accent;
            border = Border.all(color: accent, width: 2);
            shadow = [
              BoxShadow(
                  color: accent.withOpacity(0.6),
                  blurRadius: 22,
                  spreadRadius: 1),
            ];
            break;
          case PlayerStyle.wave:
            fill = Colors.white;
            iconColor = Colors.black;
            radius = 34;
            break;
        }

        return GestureDetector(
          onTap: loading ? null : c.playPause,
          child: Container(
            width: w,
            height: h,
            decoration: BoxDecoration(
              color: fill,
              shape: isCircle ? BoxShape.circle : BoxShape.rectangle,
              borderRadius: isCircle ? null : BorderRadius.circular(radius),
              border: border,
              boxShadow: shadow,
            ),
            child: Center(
              child: loading
                  ? SizedBox(
                      width: 26,
                      height: 26,
                      child: CircularProgressIndicator(
                        strokeWidth: 2.5,
                        color: iconColor,
                      ),
                    )
                  : Icon(
                      playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                      size: 38,
                      color: iconColor,
                    ),
            ),
          ),
        );
      },
    );
  }

  Widget _controls(PlayerStyle style, PlayerController c, Color accent) {
    final rounded = style == PlayerStyle.glass || style == PlayerStyle.wave;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        StreamBuilder<bool>(
          stream: c.player.shuffleModeEnabledStream,
          builder: (context, snap) {
            final enabled = snap.data ?? false;
            return IconButton(
              iconSize: 22,
              tooltip: 'Aleatório',
              icon:
                  Icon(Icons.shuffle, color: enabled ? accent : Colors.white70),
              onPressed: () => c.player.setShuffleModeEnabled(!enabled),
            );
          },
        ),
        IconButton(
          iconSize: 36,
          icon: Icon(
              rounded ? Icons.skip_previous_rounded : Icons.skip_previous,
              color: Colors.white),
          onPressed: c.previous,
        ),
        _playButton(style, c, accent),
        IconButton(
          iconSize: 36,
          icon: Icon(rounded ? Icons.skip_next_rounded : Icons.skip_next,
              color: Colors.white),
          onPressed: c.next,
        ),
        StreamBuilder<LoopMode>(
          stream: c.player.loopModeStream,
          builder: (context, snap) {
            final mode = snap.data ?? LoopMode.off;
            final icon = mode == LoopMode.one ? Icons.repeat_one : Icons.repeat;
            final active = mode != LoopMode.off;
            return IconButton(
              iconSize: 22,
              tooltip: 'Repetir',
              icon: Icon(icon, color: active ? accent : Colors.white70),
              onPressed: () {
                final next = switch (mode) {
                  LoopMode.off => LoopMode.all,
                  LoopMode.all => LoopMode.one,
                  LoopMode.one => LoopMode.off,
                };
                c.player.setLoopMode(next);
              },
            );
          },
        ),
      ],
    );
  }

  Widget _secondaryRow(SongModel song, PlayerStyle style, PlayerController c) {
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 10,
      runSpacing: 6,
      children: [
        IconButton(
          tooltip: 'Voltar 10s',
          icon: const Icon(Icons.replay_10, color: Colors.white70),
          onPressed: () => _skip(c, -10),
        ),
        SpeedButton(controller: c),
        PillButton(
          label: _abLabel,
          active: _pointA != null,
          icon: Icons.repeat_on_outlined,
          onTap: () => _handleAbTap(c),
          onLongPress: _pointA == null
              ? null
              : () {
                  setState(() {
                    _abSub?.cancel();
                    _abSub = null;
                    _pointA = null;
                    _pointB = null;
                  });
                },
        ),
        IconButton(
          tooltip: 'Avançar 10s',
          icon: const Icon(Icons.forward_10, color: Colors.white70),
          onPressed: () => _skip(c, 10),
        ),
        IconButton(
          tooltip: 'Trocar estilo',
          icon: const Icon(Icons.palette_outlined, color: Colors.white70),
          onPressed: () => _showStylePicker(context, song),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------ sheets

  void _showStylePicker(BuildContext context, SongModel song) {
    showModalBottomSheet(
      context: context,
      builder: (sheetContext) => ListenableBuilder(
        listenable: _store,
        builder: (context, _) {
          final current = _store.resolve(song.id);
          return SafeArea(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('Estilo do player',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
                for (final s in PlayerStyle.values)
                  ListTile(
                    leading: CircleAvatar(
                        radius: 10, backgroundColor: s.fallbackAccent),
                    title: Text(s.label),
                    trailing: current == s ? const Icon(Icons.check) : null,
                    onTap: () {
                      _store.setSongStyle(song.id, s);
                      Navigator.pop(sheetContext);
                    },
                  ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.library_music_outlined),
                  title: const Text('Usar em todas as músicas'),
                  subtitle: const Text('Vale para músicas sem escolha própria'),
                  onTap: () {
                    _store.setDefaultStyle(current);
                    Navigator.pop(sheetContext);
                  },
                ),
                if (_store.hasSongStyle(song.id))
                  ListTile(
                    leading: const Icon(Icons.restart_alt),
                    title: const Text('Voltar ao padrão nesta música'),
                    onTap: () {
                      _store.clearSongStyle(song.id);
                      Navigator.pop(sheetContext);
                    },
                  ),
                if (_store.defaultStyle != null)
                  ListTile(
                    leading: const Icon(Icons.auto_awesome),
                    title: const Text('Remover estilo padrão (automático)'),
                    onTap: () {
                      _store.setDefaultStyle(null);
                      Navigator.pop(sheetContext);
                    },
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _showLyricsSheet(BuildContext context, SongModel song) {
    final theme = Theme.of(context);
    final transparentUi = theme.bottomSheetTheme.modalBackgroundColor != null;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor:
          transparentUi ? null : theme.colorScheme.surfaceContainerHigh,
      shape: transparentUi
          ? null
          : const RoundedRectangleBorder(
              borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
            ),
      builder: (sheetContext) => LyricsSheet(
        key: ValueKey(song.id),
        song: song,
        lyricsFetcher: widget.lyricsFetcher ?? LyricsService.instance.fetch,
        positionStream: context.read<PlayerController>().player.positionStream,
        initialPosition: context.read<PlayerController>().player.position,
        onSeek: context.read<PlayerController>().seek,
      ),
    );
  }

  void _showOptionsSheet(BuildContext context, SongModel song) {
    showModalBottomSheet(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.lyrics_outlined),
              title: const Text('Letra'),
              onTap: () {
                Navigator.pop(sheetContext);
                _showLyricsSheet(context, song);
              },
            ),
            ListTile(
              leading: const Icon(Icons.playlist_add),
              title: const Text('Adicionar à playlist'),
              onTap: () {
                Navigator.pop(sheetContext);
                showDialog(
                  context: context,
                  builder: (_) => AddToPlaylistDialog(songs: [song]),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('Detalhes da música'),
              onTap: () {
                Navigator.pop(sheetContext);
                _showSongDetails(context, song);
              },
            ),
            ListTile(
              leading: Icon(Icons.delete_outline,
                  color: Theme.of(context).colorScheme.error),
              title: Text(
                'Excluir',
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              onTap: () async {
                Navigator.pop(sheetContext);
                await _confirmAndDelete(context, song);
              },
            ),
          ],
        ),
      ),
    );
  }

  void _showSongDetails(BuildContext context, SongModel song) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(song.title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Artista: ${song.artist ?? "Desconhecido"}'),
            const SizedBox(height: 8),
            Text('Álbum: ${song.album ?? "Desconhecido"}'),
            const SizedBox(height: 8),
            Text(
                'Duração: ${formatDuration(Duration(milliseconds: song.duration ?? 0))}'),
            const SizedBox(height: 8),
            Text('Gênero: ${song.genre ?? "Desconhecido"}'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Fechar'),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmAndDelete(BuildContext context, SongModel song) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Excluir música'),
        content: Text('Excluir "${song.title}"?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Excluir'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    if (widget.onDeleteSong == null) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Exclusão ainda não implementada neste app.'),
          ),
        );
      }
      return;
    }

    await widget.onDeleteSong!(song);
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Música excluída')),
      );
      Navigator.of(context).pop();
    }
  }
}

// ============================================================== painters

/// Anel de progresso: sólido com "bolinha" (vinil) ou pontilhado com brilho (neon).
class _RingPainter extends CustomPainter {
  _RingPainter({
    required this.progress,
    required this.color,
    required this.dashed,
  });

  final double progress;
  final Color color;
  final bool dashed;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);

    if (dashed) {
      const n = 96;
      final outer = size.width / 2 - 4;
      final inner = outer - 12;
      final glow = Paint()
        ..color = color
        ..strokeWidth = 4
        ..strokeCap = StrokeCap.round
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5);
      final active = Paint()
        ..color = color
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round;
      final track = Paint()
        ..color = Colors.white.withOpacity(0.16)
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round;

      for (var i = 0; i < n; i++) {
        final a = -math.pi / 2 + 2 * math.pi * i / n;
        final dir = Offset(math.cos(a), math.sin(a));
        final p1 = center + dir * inner;
        final p2 = center + dir * outer;
        if (i / n < progress) {
          canvas.drawLine(p1, p2, glow);
          canvas.drawLine(p1, p2, active);
        } else {
          canvas.drawLine(p1, p2, track);
        }
      }
    } else {
      final radius = size.width / 2 - 10;
      final rect = Rect.fromCircle(center: center, radius: radius);

      canvas.drawCircle(
        center,
        radius,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5
          ..color = Colors.white.withOpacity(0.14),
      );
      canvas.drawArc(
        rect,
        -math.pi / 2,
        2 * math.pi * progress,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5
          ..strokeCap = StrokeCap.round
          ..color = color,
      );

      final a = -math.pi / 2 + 2 * math.pi * progress;
      canvas.drawCircle(
        center + Offset(math.cos(a), math.sin(a)) * radius,
        8,
        Paint()..color = Colors.white,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.progress != progress || old.color != color || old.dashed != dashed;
}

/// Disco de vinil: fundo preto, sulcos e um brilho em cone.
class _VinylPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final r = size.width / 2;

    canvas.drawCircle(c, r, Paint()..color = const Color(0xFF0D0D0D));

    final groove = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = Colors.white.withOpacity(0.06);
    for (double f = 0.45; f < 0.98; f += 0.03) {
      canvas.drawCircle(c, r * f, groove);
    }

    final sheen = Paint()
      ..shader = SweepGradient(
        colors: [
          Colors.transparent,
          Colors.white.withOpacity(0.10),
          Colors.transparent,
          Colors.transparent,
          Colors.white.withOpacity(0.10),
          Colors.transparent,
          Colors.transparent,
        ],
        stops: const [0.0, 0.12, 0.25, 0.5, 0.62, 0.75, 1.0],
      ).createShader(Rect.fromCircle(center: c, radius: r));
    canvas.drawCircle(c, r, sheen);

    canvas.drawCircle(
      c,
      r - 1,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = Colors.white.withOpacity(0.12),
    );
  }

  @override
  bool shouldRepaint(_VinylPainter old) => false;
}

/// Forma de onda (estilizada, determinística por música) usada como barra de progresso.
class _WavePainter extends CustomPainter {
  _WavePainter({
    required this.bars,
    required this.progress,
    required this.color,
  });

  final List<double> bars;
  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final n = bars.length;
    if (n == 0) return;
    const gap = 3.0;
    final w = (size.width - gap * (n - 1)) / n;
    final active = Paint()..color = color;
    final idle = Paint()..color = Colors.white.withOpacity(0.24);

    for (var i = 0; i < n; i++) {
      final h = math.max(4.0, bars[i] * size.height);
      final x = i * (w + gap);
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, (size.height - h) / 2, w, h),
        Radius.circular(w / 2),
      );
      canvas.drawRRect(rect, i / n < progress ? active : idle);
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.progress != progress || old.color != color || old.bars != bars;
}
