import 'dart:math' as math;
import 'dart:typed_data';

/// Synthesizes a mono 16-bit PCM WAV sine tone for the speaker test (DEV-12). The amplitude is kept
/// moderate and the tone fades in/out to avoid clicks; playback volume is the device's current volume.
class WavTone {
  WavTone._();

  static Uint8List sine({
    double frequency = 440,
    Duration duration = const Duration(seconds: 3),
    int sampleRate = 44100,
    double amplitude = 0.3,
    Duration fade = const Duration(milliseconds: 30),
  }) {
    if (frequency <= 0 || frequency >= sampleRate / 2) throw ArgumentError.value(frequency, 'frequency', 'must be between 0 and Nyquist');
    if (sampleRate <= 0) throw ArgumentError.value(sampleRate, 'sampleRate');
    final amp = amplitude.clamp(0.0, 1.0);
    final samples = (sampleRate * duration.inMicroseconds / 1e6).round();
    final fadeSamples = math.min((sampleRate * fade.inMicroseconds / 1e6).round(), samples ~/ 2);
    const headerSize = 44;
    final dataSize = samples * 2;
    final bytes = ByteData(headerSize + dataSize);
    void ascii(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        bytes.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    ascii(0, 'RIFF');
    bytes.setUint32(4, 36 + dataSize, Endian.little);
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    bytes.setUint32(16, 16, Endian.little); // PCM chunk size
    bytes.setUint16(20, 1, Endian.little); // PCM
    bytes.setUint16(22, 1, Endian.little); // mono
    bytes.setUint32(24, sampleRate, Endian.little);
    bytes.setUint32(28, sampleRate * 2, Endian.little); // byte rate
    bytes.setUint16(32, 2, Endian.little); // block align
    bytes.setUint16(34, 16, Endian.little); // bits per sample
    ascii(36, 'data');
    bytes.setUint32(40, dataSize, Endian.little);

    for (var i = 0; i < samples; i++) {
      var env = 1.0;
      if (fadeSamples > 0) {
        if (i < fadeSamples) env = i / fadeSamples;
        if (i >= samples - fadeSamples) env = (samples - 1 - i) / fadeSamples;
      }
      final v = math.sin(2 * math.pi * frequency * i / sampleRate) * amp * env;
      bytes.setInt16(headerSize + i * 2, (v * 32767).round().clamp(-32768, 32767), Endian.little);
    }
    return bytes.buffer.asUint8List();
  }
}
