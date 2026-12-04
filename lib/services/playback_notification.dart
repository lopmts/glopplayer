import 'package:audio_service/audio_service.dart';

class PlaybackNotification {
  static const favoriteAction = 'glopplayer.favorite';

  final bool isFavorite;

  const PlaybackNotification({this.isFavorite = false});

  PlaybackNotification withFavorite(bool isFavorite) =>
      PlaybackNotification(isFavorite: isFavorite);

  List<MediaControl> controls({required bool playing}) => [
        MediaControl.skipToPrevious,
        playing ? MediaControl.pause : MediaControl.play,
        MediaControl.skipToNext,
        MediaControl.custom(
          name: favoriteAction,
          androidIcon: isFavorite
              ? 'drawable/ic_notification_favorite_filled'
              : 'drawable/ic_notification_favorite',
          label: isFavorite ? 'Remover dos favoritos' : 'Favoritar',
        ),
        const MediaControl(
          androidIcon: 'drawable/ic_notification_close',
          label: 'Fechar',
          action: MediaAction.stop,
        ),
      ];
}
