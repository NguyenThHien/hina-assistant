import struct

from hina.preprocess.audio import audio_metrics, prepare_audio


def test_silence_and_real_pcm_level_are_measured_consistently():
    silence = b"\x00\x00" * 16000
    assert audio_metrics(silence) == {"duration_s": 1.0, "rms_db": -96.0, "sample_rate": 16000}
    signal = struct.pack("<h", 3277) * 8000
    raw = audio_metrics(signal)
    assert raw["duration_s"] == 0.5
    assert -20.1 < raw["rms_db"] < -19.9
    assert audio_metrics(prepare_audio(signal)) == raw
