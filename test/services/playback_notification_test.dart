import 'package:audio_service/audio_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:glopplayer/services/playback_notification.dart';

void main() {
  test('shows transport, favorite, and close controls', () {
    final controls = const PlaybackNotification().controls(playing: true);

    expect(
      controls.map((control) => control.action),
      [
        MediaAction.skipToPrevious,
        MediaAction.pause,
        MediaAction.skipToNext,
        MediaAction.custom,
        MediaAction.stop,
      ],
    );
  });

  test('reflects favorite state in its icon and action label', () {
    final favoriteControl = const PlaybackNotification()
        .withFavorite(true)
        .controls(playing: false)[3];

    expect(favoriteControl.androidIcon,
        'drawable/ic_notification_favorite_filled');
    expect(favoriteControl.label, 'Remover dos favoritos');
  });
}
