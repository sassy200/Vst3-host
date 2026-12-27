# Vst3-host

Runs macOS VST3 plug-ins on iPad, as an app and as AUv3 instrument and effect extensions.

## Builds

Each build produces two unsigned IPAs:

- `Vst3Host-unsigned`: the everyday one.
- `Vst3Host-with-VOCALETTE`: the same plus VOCALETTE and its voice models, a much larger download.

## Host features

- Plug-ins receive the host's tempo, position and transport; the app has its own tempo control.
- Latency, tail length and bypass are reported to the host.
- Your own presets, shared between the app and both extensions, and the host's user presets.
- The app reopens the last plug-in and its settings.
- Stop all notes, CPU, sample rate, buffer and free memory readouts, diagnostics.
