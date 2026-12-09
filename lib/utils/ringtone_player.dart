import 'package:audioplayers/audioplayers.dart';

/// Проигрывание гудков ожидающего вызова.
///
/// Звук зациклен (период 1с/4с), поэтому зацикливание включается
/// на уровне плеера через ReleaseMode.loop.
class RingtonePlayer {
  final AudioPlayer _player = AudioPlayer();
  bool _playing = false;

  Future<void> start() async {
    if (_playing) return;
    _playing = true;
    await _player.setReleaseMode(ReleaseMode.loop);
    await _player.play(AssetSource('assets/ringing.wav'));
  }

  Future<void> stop() async {
    if (!_playing) return;
    _playing = false;
    await _player.stop();
  }
}